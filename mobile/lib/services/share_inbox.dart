import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A file another app shared with this one, kept until Drime has it
class WaitingFile {
  final String id;
  final String name;
  final DateTime modified;

  /// The account it was meant for. null: nobody was signed in, so it is for the next one.
  final String? account;

  const WaitingFile({required this.id, required this.name, required this.modified, this.account});

  // New fields must be optional: files of an earlier version wait here, too.
  factory WaitingFile.fromJson(Map<String, dynamic> json) => WaitingFile(
    id: json['id'] as String,
    name: json['name'] as String,
    modified: DateTime.fromMillisecondsSinceEpoch(json['modified'] as int, isUtc: true),
    account: json['account'] as String?,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'modified': modified.millisecondsSinceEpoch,
    'account': account,
  };
}

/// Shared files in the app's own storage, as `ShareInbox` of the iPhone app: `<id>.data` first and then its note
/// `<id>.json`, so that a copy that was cut off is never taken for a file.
class ShareInbox {
  final Future<Directory> Function() _support;

  const ShareInbox({this._support = getApplicationSupportDirectory});

  Future<Directory> get _directory async => Directory(p.join((await _support()).path, 'share-inbox'));

  Future<File> file(WaitingFile item) async => File(p.join((await _directory).path, '${item.id}.data'));

  /// Takes the file over. If that fails, it is still where it was.
  Future<WaitingFile> put(File source, {String? account}) async {
    final directory = await (await _directory).create(recursive: true);
    final random = Random.secure();
    final item = WaitingFile(
      id: '${DateTime.now().microsecondsSinceEpoch}-${random.nextInt(1 << 32).toRadixString(16)}',
      name: p.basename(source.path),
      modified: source.lastModifiedSync().toUtc(),
      account: account,
    );
    final target = await file(item);
    var isMoved = true;
    try {
      await source.rename(target.path);
    } on FileSystemException {
      // another storage
      isMoved = false;
      await source.copy(target.path);
    }
    try {
      final note = File(p.join(directory.path, '${item.id}.part'));
      await note.writeAsString(jsonEncode(item.toJson()), flush: true);
      await note.rename(p.join(directory.path, '${item.id}.json'));
    } on FileSystemException {
      isMoved ? await target.rename(source.path) : await target.delete();
      rethrow;
    }
    if (!isMoved) {
      await source.delete().then((_) {}, onError: (_) {});
    }
    return item;
  }

  /// Oldest first
  Future<List<WaitingFile>> list() async {
    final directory = await _directory;
    if (!directory.existsSync()) {
      return const [];
    }
    final items = <WaitingFile>[];
    await for (final note in directory.list()) {
      if (note is! File || p.extension(note.path) != '.json') {
        continue;
      }
      try {
        final item = WaitingFile.fromJson(jsonDecode(await note.readAsString()) as Map<String, dynamic>);
        if ((await file(item)).existsSync()) {
          items.add(item);
        }
      } on Exception catch (error) {
        Logger('ShareInbox').warning('A note could not be read', error);
      }
    }
    return items..sort((a, b) => a.id.compareTo(b.id));
  }

  /// Only once Drime has it.
  Future<void> remove(WaitingFile item) async {
    final directory = await _directory;
    for (final name in ['${item.id}.json', '${item.id}.data']) {
      await File(p.join(directory.path, name)).delete().then((_) {}, onError: (_) {});
    }
  }
}

final shareInboxProvider = Provider((_) => const ShareInbox());

/// How many shared files wait for this account, or for whoever signs in next
final waitingSharesProvider = NotifierProvider<ShareInboxSender, int>(ShareInboxSender.new);

/// Sends what waits in the [ShareInbox]: when the app opens, after signing in, when the connection is back and with the
/// backup in the background.
class ShareInboxSender extends Notifier<int> {
  /// Smaller ones go over mobile data, too
  static const _small = DrimeApi.multipartCutoff;

  /// A failure without a status can be the file or the connection. This many in a row are the connection.
  static const _givingUp = 3;

  final _log = Logger('ShareInboxSender');

  /// Sent at this moment
  final _busy = <String>{};

  ShareInbox get _inbox => ref.read(shareInboxProvider);

  String? get _account =>
      Store.tryGet(StoreKey.accessToken) == null ? null : Store.tryGet<UserDto>(StoreKey.currentUser)?.id;

  @override
  int build() {
    unawaited(count());
    return 0;
  }

  Future<List<WaitingFile>> _mine() async {
    final account = _account;
    return [
      for (final item in await _inbox.list())
        // one that is meant for another account stays, and never goes to this one
        if (item.account == null || item.account == account) item,
    ];
  }

  Future<void> count() async {
    try {
      final waiting = await _mine();
      state = waiting.length;
    } catch (error, stack) {
      _log.warning('The shared files could not be counted', error, stack);
    }
  }

  Future<WaitingFile> put(File file) async {
    final item = await _inbox.put(file, account: _account);
    await count();
    return item;
  }

  /// Sends all that wait. Large ones wait for Wi-Fi if the backup does.
  Future<void> send() async {
    try {
      final waiting = await _mine();
      state = waiting.length;
      if (waiting.isEmpty || _account == null) {
        return;
      }
      final network = await ref.read(connectivityApiProvider).getCapabilities();
      if (network.isEmpty) {
        return;
      }
      var unreached = 0;
      for (final item in waiting) {
        if (_busy.contains(item.id) || !await _mayGo(item, network)) {
          continue;
        }
        final result = await sendOne(item);
        final status = result.statusCode;
        unreached = !result.isSuccess && (status == null || status == 0) ? unreached + 1 : 0;
        // the next ones would fail as well
        if (result.isCancelled || status == 401 || status == DrimeException.isFull || unreached == _givingUp) {
          break;
        }
      }
    } catch (error, stack) {
      _log.warning('The shared files could not be sent, they wait', error, stack);
    }
  }

  Future<bool> _mayGo(WaitingFile item, List<NetworkCapability> network) async {
    if (network.isUnmetered) {
      return true;
    }
    final config = SettingsRepository.instance.appConfig.backup;
    final isAllowed = DrimeMedia.mime(item.name).startsWith('video/')
        ? config.useCellularForVideos
        : config.useCellularForPhotos;
    return isAllowed && !network.isSavingData || await (await _inbox.file(item)).length() < _small;
  }

  /// Sends this one now, over any network. It waits for the next time if that fails.
  Future<UploadResult> sendOne(WaitingFile item, {void Function(int sent, int total)? onProgress}) async {
    final account = _account;
    if (account == null || item.account != null && item.account != account || !_busy.add(item.id)) {
      return UploadResult.cancelled();
    }
    try {
      final result = await ref
          .read(uploadRepositoryProvider)
          .uploadFile(
            file: await _inbox.file(item),
            originalFileName: item.name,
            // the day and the place are read from the file itself
            fields: {'album': 'Shared', 'fileModifiedAt': item.modified.toIso8601String()},
            cancelToken: null,
            onProgress: onProgress,
            logContext: 'shared file',
          );
      if (result.isSuccess) {
        await _inbox.remove(item);
      }
      return result;
    } finally {
      _busy.remove(item.id);
      await count();
    }
  }
}
