import 'package:crypto/crypto.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';

typedef PhoneCopy = ({LocalAsset asset, List<String> folders});

/// The same photo or video more than once on this phone, for example in the camera folder and in that of a messenger
class PhoneCopies {
  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;
  final AssetService _assets;

  const PhoneCopies(this._localAssets, this._storage, this._assets);

  /// The one to keep comes first: a favorite, then what the camera saved, then the oldest.
  Future<List<List<PhoneCopy>>> find() async {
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

  /// Every group: what stays, and what goes to the phone's trash. All files are read again before: only what is the same
  /// to the last byte goes. Returns how many went; Android asks the person, who can say no.
  Future<int> merge(List<({String keep, List<String> remove})> groups) async {
    final same = <String>[];
    for (final (:keep, :remove) in groups) {
      final wanted = await _hash(keep);
      if (wanted == null) {
        continue;
      }
      for (final id in remove) {
        if (id != keep && await _hash(id) == wanted) {
          same.add(id);
        }
      }
    }
    return _assets.deleteLocal(same);
  }

  Future<String?> _hash(String id) async {
    final file = await _storage.getFileForAsset(id);
    return file == null ? null : '${await sha256.bind(file.openRead()).first}';
  }
}
