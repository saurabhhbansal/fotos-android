import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';

/// Reads the content of files on this phone that the backup has not read, because their folder is not ticked or it did not
/// get to them yet. The app knows a file as a photo of Drime only by its content.
class PhoneFiles {
  static const _atOnce = 100;

  final LocalAssetRepository _localAssets;
  final NativeSyncApi _nativeSync;

  const PhoneFiles(this._localAssets, this._nativeSync);

  Future<void> read(List<String> localIds) async {
    for (var start = 0; start < localIds.length; start += _atOnce) {
      final results = await _nativeSync.hashAssets(localIds.skip(start).take(_atOnce).toList());
      await _localAssets.updateHashes({for (final result in results) result.assetId: ?result.hash});
    }
  }

  /// Reads the files that may be the same as one of these photos, so that each of their files on this phone is known, in
  /// all folders.
  Future<void> readLike(Iterable<BaseAsset> assets) async => read(
    {
      ...await _localAssets.getUnreadLike(assets.map((asset) => asset.remoteId).nonNulls),
      ...await _localAssets.getUnreadTwins(of: assets.map((asset) => asset.localId).nonNulls),
    }.toList(),
  );

  /// Files on this phone whose photo is in the locked folder → its item in Drime (null while it has none), also those that another device hid
  Future<Map<String, String?>> hidden() async {
    await read(await _localAssets.getUnreadLike(null));
    return _localAssets.getHiddenFiles();
  }
}
