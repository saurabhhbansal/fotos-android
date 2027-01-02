import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/restore_notice.service.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/restore_originals.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/app_hold.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/small_copies.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

/// Where the state of [account]'s restore is kept
Future<File> restoreFile(String account) async =>
    File('${(await getApplicationSupportDirectory()).path}/restore-$account.json');

/// null while it is being opened, or nobody is signed in. There is one for every account; it goes on by itself.
final restoreProvider = AsyncNotifierProvider<RestoreNotifier, RestoreOriginals?>(RestoreNotifier.new);

class RestoreNotifier extends AsyncNotifier<RestoreOriginals?> {
  @override
  Future<RestoreOriginals?> build() async {
    final account = ref.watch(currentUserProvider.select((user) => user?.id));
    if (account == null) {
      // what is left of downloads belongs to whoever was signed in
      final parts = await _partsDirectory();
      if (parts.existsSync()) {
        await parts.delete(recursive: true);
      }
      return null;
    }
    final place = _Phone(
      ref.watch(driftProvider).localAssetRepository,
      ref.watch(storageRepositoryProvider),
      ref.watch(smallCopiesProvider),
      ref.watch(driftProvider).freedAssetRepository,
      // (asked for anew: what the app knows of it is "denied" until it has asked once)
      () async => (await ref.read(galleryPermissionNotifier.notifier).getGalleryPermissionStatus()).hasAccess,
    );
    final parts = await _partsDirectory();
    final restore = RestoreOriginals(place, file: await restoreFile(account), parts: parts);
    // backup and analysis rest while photos are coming in
    var isResting = false;
    void rest(bool isOn) {
      if (isOn != isResting && DrimeService.isRunning) {
        isResting = isOn;
        unawaited(DrimeService.instance.rest(isOn));
      }
    }

    final notice = RestoreNotice(ref.watch(appHoldProvider));
    restore.changed = () {
      rest(restore.isBusy);
      notice.follow(restore);
      ref.notifyListeners();
    };
    ref.onDispose(() {
      restore.changed = null;
      rest(false);
      notice.end();
      unawaited(restore.stop());
    });
    unawaited(restore.kick());
    return restore;
  }

  static Future<Directory> _partsDirectory() async => Directory('${(await getTemporaryDirectory()).path}/restore');

  @override
  bool updateShouldNotify(AsyncValue<RestoreOriginals?> previous, AsyncValue<RestoreOriginals?> next) => true;
}

/// Photos are coming in from Drime right now
final isRestoreBusyProvider = Provider<bool>(
  (ref) => ref.watch(restoreProvider.select((restore) => restore.valueOrNull?.isBusy ?? false)),
);

final restoreOverviewProvider = FutureProvider.autoDispose<RestoreOverview?>(
  (ref) async => (await ref.watch(restoreProvider.future))?.overview(),
);

class _Phone implements RestorePlace {
  static final _log = Logger('Restore');

  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;
  final Future<bool> Function() _mayRead;
  final _phone = SmartApi();
  final SmallCopies _smallCopies;
  final FreedAssetRepository _freed;
  final _connectivity = ConnectivityApi();

  _Phone(this._localAssets, this._storage, this._smallCopies, this._freed, this._mayRead);

  @override
  Future<({String own, Map<String, String> names, int hidden, List<RestoreItem> items})> inDrime() =>
      DrimeService.instance.originals();

  @override
  Future<Set<String>> onPhone() => _localAssets.getChecksums();

  @override
  Future<List<String>> unread(String name) => _localAssets.getUnhashed(name);

  @override
  Future<String?> hash(String localId) async {
    final file = await _storage.getFileForAsset(localId);
    return file == null ? null : base64Encode((await sha256.bind(file.openRead()).first).bytes);
  }

  @override
  Future<Set<String>> originalsTaken() => _freed.getOriginalsTaken();

  @override
  Future<void> download(String id, File file, {required bool resume}) =>
      DrimeService.instance.download(id, file, resume: resume);

  @override
  Future<String?> save(File file, RestoreItem item) async {
    final left = await _freed.get([item.id]);
    final copy = left.map((asset) => asset.copyId).nonNulls.firstOrNull;
    // where its small copy is says most, then what was noted when it left, then the folder in Drime
    final folder =
        (copy == null ? null : await _smallCopies.folderOf(copy)) ??
        SmallCopies.folderNamed(left.map((asset) => asset.albumName).nonNulls.firstOrNull ?? item.album);
    return _smallCopies.saveOriginal(file, name: item.name, taken: item.taken, folder: folder);
  }

  @override
  Future<void> cameBack(RestoreItem item, String localId, String checksum) async {
    await _smallCopies.replaced([item.id]);
    await _freed.addKept([checksum]);
    if (item.isEdited) {
      await _keepEdit(item, localId, checksum);
    }
  }

  /// The original is back whatever comes of this: without it, other apps show the photo without its edit.
  Future<void> _keepEdit(RestoreItem item, String localId, String checksum) async {
    final picture = File('${(await getTemporaryDirectory()).path}/restore-edit-${item.id}');
    try {
      await DrimeService.instance.download(item.id, picture, isEdited: true);
      await _smallCopies.keepBeside(
        picture,
        originalId: localId,
        remoteId: item.id,
        checksum: checksum,
        name: item.name,
        taken: item.taken,
      );
    } catch (error, stack) {
      _log.warning('The edited picture was not saved', error, stack);
    } finally {
      if (picture.existsSync()) {
        await picture.delete();
      }
    }
  }

  @override
  Future<bool> has(String localId) async => await AssetEntity.fromId(localId) != null;

  @override
  Future<int> freeSpace() => _phone.freeSpace();

  @override
  Future<bool> isCharging() async => (await _phone.phoneState()).isCharging;

  @override
  Future<bool> isUnmetered() async => (await _connectivity.getCapabilities()).contains(NetworkCapability.unmetered);

  @override
  Future<bool> isReachable() => DrimeService.instance.isReachable();

  @override
  Future<bool> mayRead() => _mayRead();
}
