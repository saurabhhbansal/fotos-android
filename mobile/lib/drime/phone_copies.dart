import 'package:crypto/crypto.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';

typedef PhoneCopy = ({LocalAsset asset, List<String> folders});

/// The same photo or video more than once on this phone, for example in the camera folder and in that of a messenger
class PhoneCopies {
  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;
  final AssetService _assets;
  final NativeSyncApi _nativeSync;

  const PhoneCopies(this._localAssets, this._storage, this._assets, this._nativeSync);

  /// The one to keep comes first: a favorite, then what the camera saved, then the oldest.
  Future<List<List<PhoneCopy>>> find() async {
    await _readTwins();
    final groups = await _localAssets.getCopies();
    int rank(PhoneCopy copy) => (copy.asset.isFavorite ? 2 : 0) + (copy.folders.contains('Camera') ? 1 : 0);
    for (final group in groups) {
      group.sort((a, b) {
        final ranks = rank(b) - rank(a);
        return ranks != 0 ? ranks : a.asset.createdAt.compareTo(b.asset.createdAt);
      });
    }
    return groups;
  }

  /// The backup reads the photos of its own folders only. Here those of the others count too, as far as another file has
  /// the same size.
  Future<void> _readTwins() async {
    const atOnce = 100;
    final unread = await _localAssets.getUnreadTwins();
    for (var start = 0; start < unread.length; start += atOnce) {
      final results = await _nativeSync.hashAssets(unread.skip(start).take(atOnce).toList());
      await _localAssets.updateHashes({
        for (final result in results)
          if (result.hash case final hash?) result.assetId: hash,
      });
    }
  }

  /// Every group: what stays, and what goes to the phone's trash. All files are read again before: only what is the same
  /// to the last byte goes, and only while both are still the files that were read, because reading many takes a while.
  /// Returns how many went; Android asks the person, who can say no.
  Future<int> merge(List<({String keep, List<String> remove})> groups) async {
    final same = <({SeenFile kept, String id, SeenFile file})>[];
    for (final (:keep, :remove) in groups) {
      final wanted = await _read(keep);
      if (wanted == null) {
        continue;
      }
      for (final id in remove) {
        final copy = id == keep ? null : await _read(id);
        if (copy != null && copy.hash == wanted.hash) {
          same.add((kept: wanted.file, id: id, file: copy.file));
        }
      }
    }
    return _assets.deleteLocal([
      for (final (:kept, :id, :file) in same)
        if (await _isUnchanged(kept) && await _isUnchanged(file)) id,
    ]);
  }

  Future<({SeenFile file, String hash})?> _read(String id) async {
    final file = await _storage.getFileForAsset(id);
    if (file == null) {
      return null;
    }
    final seen = await DrimeProof.look(file.path);
    return seen.size < 0 ? null : (file: seen, hash: '${await sha256.bind(file.openRead()).first}');
  }

  static Future<bool> _isUnchanged(SeenFile file) async => await DrimeProof.look(file.path) == file;
}
