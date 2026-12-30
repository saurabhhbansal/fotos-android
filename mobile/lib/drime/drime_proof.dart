import 'dart:io';

import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_hearts.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';

/// A file as it was when it was compared. `changed` is the time the system itself keeps: an app that puts the old date back
/// after an edit can't set it.
typedef SeenFile = ({String path, int size, DateTime modified, DateTime changed});

/// A file of this phone that Drime confirmed, and the item there that holds it
typedef ProvenFile = ({String remoteId, SeenFile file});

/// Before a photo leaves this phone because Drime has it: Drime reads its copy and compares it byte for byte with the file
/// here. What it can't confirm now stays on the phone.
class DrimeProof {
  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;

  const DrimeProof(this._localAssets, this._storage);

  /// Those of [localIds] that may go, in the same order, with their file as it was before it was read. [uploaded]: photos sent just now, which the app's own listing may
  /// not have yet. None if [isCancelled] says so on the way.
  Future<Map<String, ProvenFile>> proven(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
    void Function(int done, int total)? progress,
    bool Function()? isCancelled,
  }) async {
    // a favorite stays until Drime knows that it is one
    final wanted = localIds.toSet().difference(await PhoneHearts(_localAssets).notInDrime(localIds));
    final inDrime = {
      ...await _localAssets.getRemoteIds(wanted),
      for (final MapEntry(:key, :value) in uploaded.entries)
        if (wanted.contains(key)) key: value,
    };
    final proven = <String>{};
    final seen = <String, SeenFile>{};
    var done = localIds.length - inDrime.length;
    progress?.call(done, localIds.length);

    // a part at a time: thousands of paths are not looked up before the first is compared
    final pending = inDrime.entries.toList();
    for (var at = 0; at < pending.length; at += 100) {
      final part = pending.skip(at).take(100);
      final paths = <String, String>{};
      final localOf = <String, List<String>>{};
      for (final MapEntry(key: localId, value: remoteId) in part) {
        final file = await _storage.getFileForAsset(localId);
        if (file == null) {
          done++;
          continue;
        }
        // several files of this phone can be the same photo: each is compared
        final key = '$remoteId#${(localOf[remoteId] ??= []).length}';
        localOf[remoteId]!.add(localId);
        paths[key] = file.path;
        seen[localId] = await look(file.path);
      }
      await for (final (:id, :isProven) in DrimeService.instance.prove(paths)) {
        final [remoteId, index] = id.split('#');
        if (isProven) {
          proven.add(localOf[remoteId]![int.parse(index)]);
        }
        progress?.call(++done, localIds.length);
        if (isCancelled?.call() ?? false) {
          return const {};
        }
      }
    }
    return {
      for (final id in localIds)
        if (proven.contains(id)) id: (remoteId: inDrime[id]!, file: seen[id]!),
    };
  }

  /// Those of [ids] whose file is still the one that was compared: asked right before they go, because comparing many takes a
  /// while. One that is gone meanwhile is not among them.
  Future<List<String>> unchanged(Iterable<String> ids, Map<String, ProvenFile> proven) async {
    final same = <String>[];
    for (final id in ids) {
      final before = proven[id]?.file;
      if (before != null && before.size >= 0 && await look(before.path) == before) {
        same.add(id);
      }
    }
    return same;
  }

  /// `size` is -1 when there is no such file.
  static Future<SeenFile> look(String path) async {
    final now = await FileStat.stat(path);
    final isThere = now.type == FileSystemEntityType.file;
    return (path: path, size: isThere ? now.size : -1, modified: now.modified, changed: now.changed);
  }
}
