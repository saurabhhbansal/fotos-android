import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';

final cleanupServiceProvider = Provider<CleanupService>((ref) {
  final localAssets = ref.watch(driftProvider).localAssetRepository;
  return CleanupService(
    localAssets,
    ref.watch(assetMediaRepositoryProvider),
    DrimeProof(localAssets, ref.watch(storageRepositoryProvider)),
  );
});

class CleanupService {
  static final int _deleteBatchSize = CurrentPlatform.isAndroid ? 2000 : 10000;

  final LocalAssetRepository _localAssetRepository;
  final AssetMediaRepository _assetMediaRepository;

  final DrimeProof _proof;

  const CleanupService(this._localAssetRepository, this._assetMediaRepository, this._proof);

  /// Removes from this phone what stays in Drime: only files that Drime has just confirmed byte for byte. The rest is
  /// left alone. `kept`: how many that were.
  Future<({int deleted, int kept})> removeStoredInDrime(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
    void Function(int done, int total)? progress,
    bool Function()? isCancelled,
    bool trash = true,
  }) async {
    final proven = await _proof.proven(localIds, uploaded: uploaded, progress: progress, isCancelled: isCancelled);
    if (isCancelled?.call() ?? false) {
      return (deleted: 0, kept: 0);
    }
    final deleted = await deleteLocalAssets(proven, trash: trash);
    return (deleted: deleted, kept: localIds.length - proven.length);
  }

  Future<RemovalCandidatesResult> getRemovalCandidates(
    String userId,
    DateTime cutoffDate, {
    AssetKeepType keepMediaType = AssetKeepType.none,
    bool keepFavorites = true,
    Set<String> keepAlbumIds = const {},
  }) {
    return _localAssetRepository.getRemovalCandidates(
      userId,
      cutoffDate,
      keepMediaType: keepMediaType,
      keepFavorites: keepFavorites,
      keepAlbumIds: keepAlbumIds,
    );
  }

  Future<int> deleteLocalAssets(List<String> localIds, {bool trash = true}) async {
    if (localIds.isEmpty) {
      return 0;
    }

    int deletedCount = 0;

    for (int index = 0; index < localIds.length; index += _deleteBatchSize) {
      final end = index + _deleteBatchSize < localIds.length ? index + _deleteBatchSize : localIds.length;
      final batch = localIds.sublist(index, end);

      final deletedIds = await _assetMediaRepository.deleteAll(batch, trash: trash);
      if (deletedIds.isNotEmpty) {
        await _localAssetRepository.deleteAssets(deletedIds);
        deletedCount += deletedIds.length;
      }
    }

    return deletedCount;
  }

  /// Returns album IDs that should be kept by default (e.g., messaging app albums)
  Set<String> getDefaultKeepAlbumIds(List<(String id, String name)> albums) {
    const messagingApps = ['whatsapp', 'telegram', 'signal', 'messenger', 'viber', 'wechat', 'line'];

    final toKeep = <String>{};
    for (final (id, name) in albums) {
      final albumName = name.toLowerCase();
      if (messagingApps.any((app) => albumName.contains(app))) {
        toKeep.add(id);
      }
    }
    return toKeep;
  }
}
