import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_hearts.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';

/// A file as it was when it was compared. `changed` is the time the system itself keeps: an app that puts the old date back
/// after an edit can't set it.
typedef SeenFile = ({String path, int size, DateTime modified, DateTime changed});

/// A file of this phone that Drime confirmed, and the item there that holds it
typedef ProvenFile = ({String remoteId, String sha256, SeenFile file});

/// Before a photo leaves this phone because Drime has it: Drime reads its copy and compares it byte for byte with the file
/// here. What it can't confirm now stays on the phone.
class DrimeProof {
  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;

  const DrimeProof(this._localAssets, this._storage);

  /// Those of [localIds] that may go, in the same order, with their file as it was before it was read. [uploaded]: photos sent just now, which the app's own listing may
  /// not have yet. None if [isCancelled] says so on the way. [readBack]: a large file that can't be checked otherwise may
  /// be loaded from Drime, on Wi-Fi.
  Future<Map<String, ProvenFile>> proven(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
    void Function(int done, int total)? progress,
    bool Function()? isCancelled,
    bool readBack = false,
  }) async {
    // a favorite stays until Drime knows that it is one
    final wanted = localIds.toSet().difference(await PhoneHearts(_localAssets).notInDrime(localIds));
    final inDrime = {
      ...await _localAssets.getRemoteIds(wanted),
      for (final MapEntry(:key, :value) in uploaded.entries)
        if (wanted.contains(key)) key: value,
    };
    final proven = <String, String>{};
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
      await for (final (:id, :sha256) in DrimeService.instance.prove(paths, readBack: readBack)) {
        final [remoteId, index] = id.split('#');
        if (sha256 != null) {
          proven[localOf[remoteId]![int.parse(index)]] = sha256;
        }
        progress?.call(++done, localIds.length);
        if (isCancelled?.call() ?? false) {
          return const {};
        }
      }
    }
    return {
      for (final id in localIds)
        if (proven[id] case final sha256?) id: (remoteId: inDrime[id]!, sha256: sha256, file: seen[id]!),
    };
  }

  /// Those of [ids] that may still go. Asked right before they do, because comparing many takes a while: Drime still holds
  /// the same file, not in its trash, and the one here was not changed. Throws a [DrimeException] if Drime can't be asked.
  Future<List<String>> stillTrue(Iterable<String> ids, Map<String, ProvenFile> proven) async {
    final compared = ids.where(proven.containsKey).toList();
    // (one made a favorite since, which Drime does not know yet, stays after all)
    final loved = await PhoneHearts(_localAssets).notInDrime(compared);
    final asked = compared.whereNot(loved.contains).toList();
    final held = await DrimeService.instance.stillHolds({
      for (final id in asked) proven[id]!.remoteId: proven[id]!.sha256,
    });
    return unchanged(asked.where((id) => held.contains(proven[id]!.remoteId)), proven);
  }

  /// Which of these items Drime still holds, each with the content it had on this phone (base64 of the SHA-256). Throws a
  /// [DrimeException] if Drime can't be asked.
  Future<Set<String>> held(Map<String, String> checksums) => DrimeService.instance.stillHolds({
    for (final MapEntry(key: id, value: checksum) in checksums.entries)
      // (Drime has no hash of some files, and the app gives them one of its own)
      if (!checksum.startsWith('drime:'))
        id: base64Decode(checksum).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
  });

  /// Those of [ids] whose file is still the one that was compared. One that is gone meanwhile is not among them.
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
