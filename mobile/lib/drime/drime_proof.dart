import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_hearts.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';

/// Before a photo leaves this phone because Drime has it: Drime reads its copy and compares it byte for byte with the file
/// here. What it can't confirm now stays on the phone.
class DrimeProof {
  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;

  const DrimeProof(this._localAssets, this._storage);

  /// Those of [localIds] that may go, in the same order. [uploaded]: photos sent just now, which the app's own listing may
  /// not have yet. None if [isCancelled] says so on the way.
  Future<List<String>> proven(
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
      }
      await for (final (:id, :isProven) in DrimeService.instance.prove(paths)) {
        final [remoteId, index] = id.split('#');
        if (isProven) {
          proven.add(localOf[remoteId]![int.parse(index)]);
        }
        progress?.call(++done, localIds.length);
        if (isCancelled?.call() ?? false) {
          return const [];
        }
      }
    }
    return localIds.where(proven.contains).toList();
  }
}
