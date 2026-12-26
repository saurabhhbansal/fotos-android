import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/small_copies.dart';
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
    SmallCopies(),
  );
});

class CleanupService {
  static final int _deleteBatchSize = CurrentPlatform.isAndroid ? 2000 : 10000;

  final LocalAssetRepository _localAssetRepository;
  final AssetMediaRepository _assetMediaRepository;

  final DrimeProof _proof;
  final SmallCopies _smallCopies;

  const CleanupService(this._localAssetRepository, this._assetMediaRepository, this._proof, this._smallCopies);

  /// Removes from this phone what stays in Drime: only files that Drime has just confirmed byte for byte. The rest is
  /// left alone. `kept`: how many that were. With [smallCopies] a small copy of each photo takes its place.
  Future<({int deleted, int kept})> removeStoredInDrime(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
    void Function(int done, int total)? progress,
    bool Function()? isCancelled,
    bool trash = true,
    bool smallCopies = false,
  }) async {
    final proven = await _proof.proven(localIds, uploaded: uploaded, progress: progress, isCancelled: isCancelled);
    if (isCancelled?.call() ?? false) {
      return (deleted: 0, kept: 0);
    }
    final deleted = smallCopies ? await _replace(proven, trash: trash) : await deleteLocalAssets(proven, trash: trash);
    return (deleted: deleted, kept: localIds.length - proven.length);
  }

  /// The small copies are made first, but only get their place when the original went: Android asks the person, who can
  /// say no.
  Future<int> _replace(List<String> localIds, {required bool trash}) async {
    var deleted = 0;
    // (they need room for a moment, which is what is short here)
    for (final part in localIds.slices(500)) {
      final copies = <String, SmallCopy>{};
      for (final id in part) {
        final asset = await _localAssetRepository.getById(id);
        final copy = asset == null ? null : await _smallCopies.make(asset);
        if (copy != null) {
          copies[id] = copy;
        }
      }
      final gone = (await _assetMediaRepository.deleteAll(part, trash: trash)).toSet();
      if (gone.isNotEmpty) {
        await _localAssetRepository.deleteAssets(gone.toList());
      }
      deleted += gone.length;
      for (final MapEntry(key: id, value: copy) in copies.entries) {
        await (gone.contains(id) ? _smallCopies.keep(copy) : _smallCopies.discard(copy));
      }
      if (gone.isEmpty) {
        break;
      }
    }
    return deleted;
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
