import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:background_downloader/background_downloader.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/config/share_config.dart';
import 'package:immich_mobile/drime/video_details.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';

/// A file staged for the share sheet. [tempEntity] is the temp file or
/// directory to delete afterwards, null when [file] is a gallery original.
typedef _ShareFile = ({File file, FileSystemEntity? tempEntity, String displayName});

final assetMediaRepositoryProvider = Provider(
  (ref) => AssetMediaRepository(
    ref.watch(nativeSyncApiProvider),
    ref.watch(storageRepositoryProvider),
    ref.watch(connectivityApiProvider),
    SmartApi(),
    bytesInDrime: (ids) => ref.read(driftProvider).remoteAssetRepository.getTotalSize(ids),
  ),
);

class NotEnoughSpace implements Exception {
  final int need;
  final int free;

  const NotEnoughSpace({required this.need, required this.free});
}

class AssetMediaRepository {
  final NativeSyncApi _nativeSyncApi;
  final StorageRepository _storageRepository;
  final ConnectivityApi _connectivity;
  final SmartApi _phone;
  static final Logger _log = Logger("AssetMediaRepository");
  static final int _deletePartSize = CurrentPlatform.isAndroid ? 500 : 10000;

  /// How large the originals of these photos in Drime are
  final Future<int> Function(List<String> remoteIds)? bytesInDrime;

  const AssetMediaRepository(
    this._nativeSyncApi,
    this._storageRepository,
    this._connectivity,
    this._phone, {
    this.bytesInDrime,
  });

  Future<bool> _androidSupportsTrash() async {
    if (Platform.isAndroid) {
      final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
      final AndroidDeviceInfo androidInfo = await deviceInfo.androidInfo;
      final int sdkVersion = androidInfo.version.sdkInt;
      return sdkVersion >= 30;
    }
    return false;
  }

  Future<List<String>> deleteAll(List<String> ids, {bool trash = true}) async {
    if (trash && CurrentPlatform.isAndroid && await _androidSupportsTrash()) {
      return PhotoManager.editor.android.moveToTrash(
        ids.map((e) => AssetEntity(id: e, width: 1, height: 1, typeInt: 0)).toList(),
      );
    }
    // (older Androids look the files up in their database, which takes 999 at a time)
    final deleted = <String>[];
    for (var at = 0; at < ids.length; at += _deletePartSize) {
      deleted.addAll(await PhotoManager.editor.deleteWithIds(ids.skip(at).take(_deletePartSize).toList()));
    }
    return deleted;
  }

  Future<bool> _restoreFromTrashById(String mediaId, int type) async {
    try {
      return await _nativeSyncApi.restoreFromTrashById(mediaId, type);
    } catch (e, s) {
      _log.warning('Error restore file from trash by Id', e, s);
      return false;
    }
  }

  /// Out of the phone's trash, with one question of Android for all of them, unless the app may do it without. false: they
  /// are still in there.
  Future<bool> restoreAllFromTrash(Iterable<LocalAsset> assets, {List<String> pictures = const []}) {
    List<String> idsOf(bool isVideo) => [
      for (final asset in assets)
        if (asset.isVideo == isVideo) asset.id,
    ];
    return _nativeSyncApi.restoreFromTrash([...idsOf(false), ...pictures], idsOf(true));
  }

  Future<List<String>> restoreAssetsFromTrash(Iterable<LocalAsset> assets) async {
    final restoredIds = <String>[];
    for (final asset in assets) {
      _log.info("Restoring from trash, localId: ${asset.id}, checksum: ${asset.checksum}");
      final result = await _restoreFromTrashById(asset.id, asset.type.index);
      if (result) {
        restoredIds.add(asset.id);
      }
    }
    return restoredIds;
  }

  Future<String?> getOriginalFilename(String id) async {
    final entity = await AssetEntity.fromId(id);
    if (entity == null) {
      return null;
    }

    try {
      // titleAsync gets the correct original filename for some assets on iOS
      // otherwise using the `entity.title` would return a random GUID
      final originalFilename = await entity.titleAsync;
      // treat empty filename as missing
      return originalFilename.isNotEmpty ? originalFilename : null;
    } catch (e) {
      _log.warning("Failed to get original filename for asset: $id. Error: $e");
      return null;
    }
  }

  @protected
  @visibleForTesting
  Future<void> cleanupTempFiles(List<FileSystemEntity> tempFiles) async {
    await Future.wait(
      tempFiles.map((file) async {
        try {
          if (file.existsSync()) {
            await file.delete(recursive: true);
          }
        } catch (e) {
          _log.warning("Failed to delete a temporary file", e);
        }
      }),
    );
    // a share download lives in a directory named after its task
    await FileDownloader().database.deleteRecordsWithIds(
      tempFiles.whereType<Directory>().map((directory) => p.basename(directory.path)),
    );
  }

  Future<void> cleanupStaleShareFiles() async {
    final records = await FileDownloader().database.allRecords(group: kShareDownloadGroup);
    await FileDownloader().cancelTasksWithIds(records.map((record) => record.taskId));
    final directories = await Future.wait(records.map((record) async => File(await record.task.filePath()).parent));
    await cleanupTempFiles([...directories, await _shareCopies()]);
    await _removeSharedCopies();
  }

  static final RegExp _pathSeparators = RegExp(r'[\\/]');

  static String _sanitizeFilename(String filename) {
    return filename.replaceAll(_pathSeparators, '_');
  }

  static String _getOriginalShareFilename(BaseAsset asset) {
    final hasUsableName = asset.name.replaceAll(_pathSeparators, '').isNotEmpty;
    return hasUsableName ? _sanitizeFilename(asset.name) : _shareFallbackName(asset);
  }

  static String _shareFallbackName(BaseAsset asset) => asset.remoteId ?? asset.localId ?? 'asset';

  /// The name of the photo, with the ending of the file that is really sent. An edit made in the app is always a JPEG.
  static String _shareDisplayName(BaseAsset asset, {required bool unedited}) {
    final name = _getOriginalShareFilename(asset);
    return asset.isEdited && !unedited ? '${p.basenameWithoutExtension(name)}.jpg' : name;
  }

  static String _ordinalShareFilename(String filename, int occurrence) =>
      '${p.basenameWithoutExtension(filename)} ($occurrence)${p.extension(filename)}';

  bool _isCancelled(Completer<void>? cancelCompleter) => cancelCompleter?.isCompleted ?? false;

  Future<_ShareFile?> _getLocalShareFile(BaseAsset asset, String localId, String displayName) async {
    final file = await _storageRepository.getFileForAsset(localId);
    if (file == null || !file.existsSync()) {
      _log.warning("Local original file not found for sharing: ${asset.heroTag}");
      return null;
    }

    return (file: file, tempEntity: CurrentPlatform.isIOS ? file : null, displayName: displayName);
  }

  static const _mostTries = 5;

  /// However long it takes: a connection that breaks, or an app that was in the background for a while, is no reason to
  /// leave a photo out. null: it can't be had, or the person cancelled.
  Future<_ShareFile?> _getRemoteShareFile(
    BaseAsset asset,
    String remoteId, {
    required bool unedited,
    required String displayName,
    Completer<void>? cancelCompleter,
    required void Function(double progress) onProgress,
  }) async {
    var tries = 0;
    while (!_isCancelled(cancelCompleter)) {
      final (:file, :mayComeLater) = await _downloadShareFile(
        taskId: 'share-original-$remoteId-${DateTime.now().microsecondsSinceEpoch}',
        url: getOriginalUrlForRemoteId(remoteId, edited: asset.isEdited && !unedited),
        displayName: displayName,
        cancelCompleter: cancelCompleter,
        onProgress: onProgress,
      );
      if (file != null || !mayComeLater) {
        return file;
      }
      if (await isAway()) {
        await pause(const Duration(seconds: 3));
        continue;
      }
      if (++tries >= _mostTries) {
        return null;
      }
      await pause(Duration(seconds: min(10, 1 << tries)));
    }
    return null;
  }

  /// The app is in the background, or there is no connection: a download that fails now says nothing.
  @protected
  @visibleForTesting
  Future<bool> isAway() async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed && state != AppLifecycleState.inactive) {
      return true;
    }
    return (await _connectivity.getCapabilities()).isEmpty;
  }

  @protected
  @visibleForTesting
  Future<void> pause(Duration duration) => Future.delayed(duration);

  Future<({_ShareFile? file, bool mayComeLater})> _downloadShareFile({
    required String taskId,
    required String url,
    required String displayName,
    Completer<void>? cancelCompleter,
    required void Function(double progress) onProgress,
  }) async {
    final task = DownloadTask(
      taskId: taskId,
      url: url,
      headers: ApiService.getRequestHeaders(),
      filename: displayName,
      directory: taskId,
      baseDirectory: BaseDirectory.temporary,
      group: kShareDownloadGroup,
      updates: Updates.statusAndProgress,
    );
    final downloader = FileDownloader();
    final statusUpdate = await downloader.download(
      task,
      onProgress: (value) {
        if (_isCancelled(cancelCompleter)) {
          unawaited(downloader.cancelTaskWithId(taskId));
          return;
        }
        onProgress(value);
      },
    );

    final file = File(await task.filePath());
    if (!_isCancelled(cancelCompleter) && statusUpdate.status == TaskStatus.complete) {
      return (file: (file: file, tempEntity: file.parent, displayName: displayName), mayComeLater: false);
    }

    await cleanupTempFiles([file.parent]);
    if (_isCancelled(cancelCompleter)) {
      return (file: null, mayComeLater: false);
    }
    // (the name of a photo is nobody's business)
    _log.warning("Share download failed with status ${statusUpdate.status}", statusUpdate.exception);
    final code = statusUpdate.responseStatusCode ?? 0;
    final isFinal =
        code >= 400 && code < 500 && code != 408 && code != 429 || statusUpdate.status == TaskStatus.notFound;
    return (file: null, mayComeLater: !isFinal);
  }

  Future<_ShareFile?> _getShareFile(
    BaseAsset asset,
    ShareConfig options, {
    Completer<void>? cancelCompleter,
    required void Function(double progress) onProgress,
  }) async {
    final displayName = _shareDisplayName(asset, unedited: options.unedited);
    final localId = asset.localId;
    if (localId != null && !asset.isEdited) {
      final file = await _getLocalShareFile(asset, localId, displayName);
      if (file != null) {
        return file;
      }
    }

    final remoteId = asset.remoteId;
    if (remoteId == null) {
      _log.warning("Asset has no remote ID for sharing: ${asset.heroTag}");
      return null;
    }

    return _getRemoteShareFile(
      asset,
      remoteId,
      unedited: options.unedited,
      displayName: displayName,
      cancelCompleter: cancelCompleter,
      onProgress: onProgress,
    );
  }

  /// The whole original in a file of its own, for a player that can't use the stream. [discard] deletes it again. null: it
  /// can't be had now.
  Future<File?> downloadOriginal(String remoteId, {required String name, required Completer<void> cancel}) async {
    final (:file, mayComeLater: _) = await _downloadShareFile(
      taskId: 'play-original-$remoteId-${DateTime.now().microsecondsSinceEpoch}',
      url: getOriginalUrlForRemoteId(remoteId, edited: false),
      displayName: _sanitizeFilename(name),
      cancelCompleter: cancel,
      onProgress: (_) {},
    );
    return file?.file;
  }

  Future<void> discard(File file) => cleanupTempFiles([file.parent]);

  static const _copiesStay = Duration(minutes: 10);

  /// share_plus leaves its copies until something else is shared. Hidden photos can be among them.
  static Future<void> _removeSharedCopies() async {
    final folder = Directory(p.join((await getTemporaryDirectory()).path, 'share_plus'));
    try {
      final oldest = DateTime.now().subtract(_copiesStay);
      await for (final file in folder.list()) {
        if (!file.statSync().changed.isAfter(oldest)) {
          await file.delete(recursive: true);
        }
      }
    } on FileSystemException {
      // there is none
    }
  }

  static Future<Directory> _shareCopies() async =>
      Directory(p.join((await getTemporaryDirectory()).path, 'share-copies'));

  /// Another file, in the form the person wants to share. null: that can't be done, and the file as it is must not go out
  /// instead.
  Future<_ShareFile?> _rewrite(_ShareFile source, ShareConfig options, {required bool isVideo}) async {
    final folder = source.tempEntity is Directory
        ? source.file.parent
        : await Directory(
            p.join((await _shareCopies()).path, '${DateTime.now().microsecondsSinceEpoch}'),
          ).create(recursive: true);
    String? path;
    try {
      path = isVideo
          ? await _rewriteVideo(source.file, options, folder)
          : await _rewritePicture(source.file, options, folder);
    } catch (error, stack) {
      _log.warning("Not rewritten for sharing", error, stack);
    }
    if (path == null) {
      if (folder.path != source.file.parent.path) {
        await cleanupTempFiles([folder]);
      }
      return null;
    }
    if (path == source.file.path) {
      if (folder.path != source.file.parent.path) {
        await cleanupTempFiles([folder]);
      }
      return source;
    }
    return (
      file: File(path),
      tempEntity: folder,
      displayName: p.extension(path) == p.extension(source.file.path)
          ? source.displayName
          : '${p.basenameWithoutExtension(source.displayName)}${p.extension(path)}',
    );
  }

  Future<String?> _rewritePicture(File file, ShareConfig options, Directory folder) =>
      _phone.sharePicture(file.path, folder.path, options.location, options.captions, options.compatible);

  Future<String?> _rewriteVideo(File file, ShareConfig options, Directory folder) async {
    final File copy;
    if (options.compatible) {
      copy = File(p.join(folder.path, 'shared.mp4'));
      if (!await _phone.shareVideo(file.path, copy.path)) {
        return null;
      }
    } else {
      copy = await file.copy(p.join(folder.path, 'shared${p.extension(file.path)}'));
    }
    final isClean = await VideoDetails.remove(copy, location: options.location, captions: options.captions);
    return isClean ? copy.path : null;
  }

  /// As of share_plus 10.1.4, sharing copies every file into a single cache
  /// folder regardless of where it came from, and equal names overwrite each
  /// other there. Downloads are renamed to their display name first since
  /// receivers only see the on-disk filename, and a name already taken in the
  /// batch gets the first free ` (n)` suffix because gallery originals cannot
  /// be renamed.
  Future<void> _resolveShareFiles(List<_ShareFile> files) async {
    final usedNames = {
      for (final shareFile in files)
        if (shareFile.tempEntity is! Directory) p.basename(shareFile.file.path),
    };
    for (var index = 0; index < files.length; index++) {
      final shareFile = files[index];
      if (shareFile.tempEntity is! Directory) {
        continue;
      }

      var occurrence = 0;
      var displayName = shareFile.displayName;
      while (usedNames.contains(displayName)) {
        displayName = _ordinalShareFilename(shareFile.displayName, ++occurrence);
      }

      usedNames.add(displayName);
      final file = await shareFile.file.rename(p.join(shareFile.file.parent.path, displayName));
      files[index] = (file: file, tempEntity: shareFile.tempEntity, displayName: displayName);
    }
  }

  /// Every file lies on the phone until it is handed over, and Android's share sheet gets a copy of its own.
  Future<int> _bytesFor(List<BaseAsset> assets, ShareConfig options) async {
    var bytes = 0;
    final inDrime = <String>[];
    for (final asset in assets) {
      final localId = asset.localId;
      final file = localId == null || asset.isEdited ? null : await _storageRepository.getFileForAsset(localId);
      if (file != null) {
        bytes += (options.needsProcessing ? 2 : 1) * await file.length();
      } else if (asset.remoteId case final id?) {
        inDrime.add(id);
      }
    }
    return bytes + 2 * (await bytesInDrime?.call(inDrime) ?? 0);
  }

  Future<void> _checkSpace(List<BaseAsset> assets, ShareConfig options) async {
    if (!CurrentPlatform.isAndroid) {
      return;
    }
    final int need;
    final int free;
    try {
      need = await _bytesFor(assets, options);
      free = await _phone.freeSpace();
    } catch (error, stack) {
      _log.warning("The free space is not known", error, stack);
      return;
    }
    if (need + _spare >= free) {
      throw NotEnoughSpace(need: need, free: free);
    }
  }

  /// Stays free for the phone and for other apps
  static const _spare = 500 * 1000 * 1000;

  /// Prepared at the same time
  static const _parallel = 2;

  /// Returns how many go out and how many could not be prepared. Throws [NotEnoughSpace] before anything is fetched.
  Future<({int shared, int missing})> shareAssets(
    List<BaseAsset> assets,
    BuildContext context, {
    ShareConfig options = const ShareConfig(),
    Completer<void>? cancelCompleter,
    void Function(double progress)? onAssetDownloadProgress,
  }) async {
    final tempFiles = <FileSystemEntity>[];
    final totalAssets = assets.length;
    const nothing = (shared: 0, missing: 0);
    final progress = List.filled(totalAssets, 0.0);

    void updateProgress(int index, double value) {
      progress[index] = value.clamp(0.0, 1.0);
      onAssetDownloadProgress?.call(progress.fold(0.0, (sum, one) => sum + one) / totalAssets);
    }

    onAssetDownloadProgress?.call(totalAssets == 0 ? 1.0 : 0.0);
    await _checkSpace(assets, options);

    final prepared = List<_ShareFile?>.filled(totalAssets, null);
    // Rewriting reads the whole picture: one at a time.
    var rewriting = Future<void>.value();
    Future<void> prepare(int index) async {
      final asset = assets[index];
      final source = await _getShareFile(
        asset,
        options,
        cancelCompleter: cancelCompleter,
        onProgress: (value) => updateProgress(index, value),
      );
      if (source?.tempEntity case final temporary?) {
        tempFiles.add(temporary);
      }
      var file = source;
      if (source != null && options.needsProcessing) {
        final before = rewriting;
        final done = Completer<void>();
        rewriting = done.future;
        await before;
        try {
          file = _isCancelled(cancelCompleter) ? null : await _rewrite(source, options, isVideo: asset.isVideo);
        } finally {
          done.complete();
        }
      }
      if (file?.tempEntity case final temporary? when !tempFiles.contains(temporary)) {
        tempFiles.add(temporary);
      }
      prepared[index] = file;
      updateProgress(index, 1);
    }

    var next = 0;
    await Future.wait([
      for (var worker = 0; worker < _parallel; worker++)
        () async {
          while (next < totalAssets && !_isCancelled(cancelCompleter)) {
            await prepare(next++);
          }
        }(),
    ]);
    if (_isCancelled(cancelCompleter)) {
      await cleanupTempFiles(tempFiles);
      return nothing;
    }
    final shareFiles = prepared.nonNulls.toList();

    if (shareFiles.isEmpty) {
      _log.warning("No asset can be retrieved for share");
      await cleanupTempFiles(tempFiles);
      return (shared: 0, missing: totalAssets);
    }

    if (_isCancelled(cancelCompleter) || !context.mounted) {
      await cleanupTempFiles(tempFiles);
      return nothing;
    }

    try {
      await _resolveShareFiles(shareFiles);
    } catch (e, s) {
      _log.warning("Failed to prepare files for sharing", e, s);
      await cleanupTempFiles(tempFiles);
      return (shared: 0, missing: totalAssets);
    }
    if (_isCancelled(cancelCompleter) || !context.mounted) {
      await cleanupTempFiles(tempFiles);
      return nothing;
    }
    final downloadedXFiles = shareFiles.map((shareFile) => XFile(shareFile.file.path)).toList();

    // we dont want to await the share result since the
    // "preparing" dialog will not disappear until
    final size = context.sizeData;
    unawaited(
      Share.shareXFiles(
        downloadedXFiles,
        sharePositionOrigin: Rect.fromPoints(Offset.zero, Offset(size.width / 3, size.height)),
      ).whenComplete(() async {
        await cleanupTempFiles(tempFiles);
        // The other app may still be reading the share sheet's copies.
        Timer(_copiesStay, () => unawaited(_removeSharedCopies()));
      }),
    );

    return (shared: downloadedXFiles.length, missing: totalAssets - downloadedXFiles.length);
  }
}
