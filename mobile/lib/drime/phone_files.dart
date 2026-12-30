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

  /// Files on this phone whose photo is in the locked folder → its item in Drime, also those that another device hid
  Future<Map<String, String>> hidden() async {
    await read(await _localAssets.getUnreadLike(null));
    return _localAssets.getHiddenFiles();
  }
}
