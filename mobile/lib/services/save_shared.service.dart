import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

final saveSharedServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return SaveSharedService(db.localAssetRepository, db.remoteAssetRepository);
});

typedef SavedShared = ({int saved, int already, int failed});

/// Photos of shared albums become own ones: a file in the phone's gallery with the time from the album's notes, which is
/// backed up like any other ([BackupScope] always counts its folder).
class SaveSharedService {
  static final _log = Logger('SaveShared');

  final LocalAssetRepository _local;
  final RemoteAssetRepository _remote;
  final Future<void> Function(String id, File file)? _download;
  final Future<String?> Function(String path, String name, int taken, String folder) _store;
  final Future<Directory> Function() _parts;

  SaveSharedService(
    this._local,
    this._remote, {
    this._download,
    Future<String?> Function(String path, String name, int taken, String folder)? store,
    Future<Directory> Function()? parts,
  }) : _store = store ?? SmartApi().save,
       _parts = parts ?? getTemporaryDirectory;

  Future<SavedShared> save(String userId, List<RemoteAsset> photos, {void Function(int done)? progress}) async {
    var saved = 0;
    var already = 0;
    var failed = 0;
    final parts = await Directory('${(await _parts()).path}/shared').create(recursive: true);
    for (final (index, photo) in photos.indexed) {
      progress?.call(index);
      final file = File('${parts.path}/${photo.id}');
      try {
        await (_download ?? DrimeService.instance.download)(photo.id, file);
        switch (await _keep(userId, file, photo)) {
          case true:
            saved += 1;
          case false:
            already += 1;
          case null:
            failed += 1;
        }
      } catch (error, stack) {
        _log.warning('A photo of a shared album was not saved', error, stack);
        failed += 1;
      } finally {
        if (file.existsSync()) {
          await file.delete();
        }
      }
    }
    return (saved: saved, already: already, failed: failed);
  }

  /// The same with a file that another app shows here
  Future<SavedShared> saveViewed(String userId, ViewedFile viewed) async {
    bool? isSaved;
    try {
      isSaved = await _keep(userId, File(viewed.path), viewed);
    } catch (error, stack) {
      _log.warning('A file of another app was not saved', error, stack);
    }
    return (saved: isSaved == true ? 1 : 0, already: isSaved == false ? 1 : 0, failed: isSaved == null ? 1 : 0);
  }

  /// true: it is saved, false: it was there already, null: the phone did not take it
  Future<bool?> _keep(String userId, File file, BaseAsset photo) async {
    final checksum = base64Encode((await sha256.bind(file.openRead()).first).bytes);
    if ((await _local.getByChecksum(checksum)).isNotEmpty || await _remote.isInLibrary(userId, checksum)) {
      return false;
    }
    final taken = photo.createdAt.millisecondsSinceEpoch;
    return await _store(file.path, photo.name, taken, 'DCIM/${BackupScope.savedFolder}') != null ? true : null;
  }
}
