import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/small_copies.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:logging/logging.dart';

final cleanupServiceProvider = Provider<CleanupService>((ref) {
  final Drift(localAssetRepository: localAssets, freedAssetRepository: freed) = ref.watch(driftProvider);
  return CleanupService(
    localAssets,
    ref.watch(assetMediaRepositoryProvider),
    DrimeProof(localAssets, ref.watch(storageRepositoryProvider)),
    ref.watch(smallCopiesProvider),
    freed,
  );
});

class CleanupService {
  static final _log = Logger('CleanupService');
  static final int _deleteBatchSize = CurrentPlatform.isAndroid ? 2000 : 10000;

  final LocalAssetRepository _localAssetRepository;
  final AssetMediaRepository _assetMediaRepository;

  final DrimeProof _proof;
  final SmallCopies _smallCopies;
  final FreedAssetRepository _freed;

  const CleanupService(
    this._localAssetRepository,
    this._assetMediaRepository,
    this._proof,
    this._smallCopies,
    this._freed,
  );

  /// Removes from this phone what stays in Drime: only files that Drime has just confirmed byte for byte. The rest is
  /// left alone. `kept`: how many that were. With [smallCopies] a small copy of each photo takes its place, and a photo
  /// this phone can't make one of is kept as well.
  ///
  /// Drime is asked once more right before each part goes. If it can't be reached then, nothing of the part goes: throws a
  /// [DrimeException] when nothing went before either, otherwise the rest is `kept`.
  ///
  /// [onProven] is told which ones Drime confirmed, before they go.
  ///
  /// A hidden photo goes only with [trash] off, as Hide does it: the phone's trash can be seen, and so can a small copy.
  Future<({int deleted, int kept})> removeStoredInDrime(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
    void Function(int done, int total)? progress,
    bool Function()? isCancelled,
    bool trash = true,
    bool smallCopies = false,
    void Function(Set<String> localIds)? onProven,
  }) async {
    final proven = await _proof.proven(localIds, uploaded: uploaded, progress: progress, isCancelled: isCancelled);
    onProven?.call(proven.keys.toSet());
    if (isCancelled?.call() ?? false) {
      return (deleted: 0, kept: 0);
    }
    final unproven = localIds.length - proven.length;
    if (smallCopies) {
      final (:deleted, :kept) = await _replace(proven, trash: trash, isCancelled: isCancelled);
      return (deleted: deleted, kept: unproven + kept);
    }
    var deleted = 0;
    var changed = 0;
    for (final part in proven.keys.toList().slices(_deleteBatchSize)) {
      final same = await _stillTrue(part, proven, isFirst: deleted == 0, trash: trash);
      if (same == null) {
        return (deleted: deleted, kept: localIds.length - deleted);
      }
      changed += part.length - same.length;
      deleted += (await _remove(same, proven, trash: trash)).gone.length;
    }
    return (deleted: deleted, kept: unproven + changed);
  }

  /// null: Drime can't be asked now.
  Future<List<String>?> _stillTrue(
    Iterable<String> ids,
    Map<String, ProvenFile> proven, {
    required bool isFirst,
    required bool trash,
  }) async {
    try {
      final same = await _proof.stillTrue(ids, proven);
      // (it can have been hidden while the others were compared)
      final hidden = trash ? await _localAssetRepository.getHidden(same) : const <String>{};
      return hidden.isEmpty ? same : same.where((id) => !hidden.contains(id)).toList();
    } on DrimeException catch (error, stack) {
      _log.warning('Drime could not be asked before the removal', error, stack);
      if (isFirst) {
        throw DrimeException(error.status, 'Drime can’t be reached. Nothing was removed from this phone.');
      }
      return null;
    }
  }

  /// Takes files off this phone, and keeps a record of those that went. `hidden`: those of them that were hidden while
  /// Android asked.
  Future<({Set<String> gone, Set<String> hidden})> _remove(
    List<String> ids,
    Map<String, ProvenFile> proven, {
    required bool trash,
  }) async {
    if (ids.isEmpty) {
      return (gone: const <String>{}, hidden: const <String>{});
    }
    final records = await _freed.describe({for (final id in ids) id: proven[id]!.remoteId});
    final gone = (await _assetMediaRepository.deleteAll(ids, trash: trash)).toSet();
    var hidden = const <String>{};
    if (gone.isNotEmpty) {
      hidden = await _localAssetRepository.getHidden(gone);
      await _freed.add(records.where((asset) => gone.contains(asset.id)));
      await _localAssetRepository.deleteAssets(gone.toList());
    }
    return (gone: gone, hidden: hidden);
  }

  /// The small copies are made first, but only get their place when the original went: Android asks the person, who can
  /// say no. Videos go without one, as the setting says. Oldest first: the phone's "recent" views and other apps sort by
  /// when a photo was added, and showed the copies shuffled.
  Future<({int deleted, int kept})> _replace(
    Map<String, ProvenFile> proven, {
    required bool trash,
    bool Function()? isCancelled,
  }) async {
    var deleted = 0;
    var kept = 0;
    final assets = {for (final id in proven.keys) id: await _localAssetRepository.getById(id)};
    final oldestFirst = proven.keys.sorted((a, b) {
      final order = (assets[a]?.createdAt ?? DateTime(0)).compareTo(assets[b]?.createdAt ?? DateTime(0));
      return order != 0 ? order : a.compareTo(b);
    });
    // (they need room for a moment, which is what is short here)
    for (final part in oldestFirst.slices(500)) {
      final copies = <String, SmallCopy>{};
      var gone = const <String>{};
      var hidden = const <String>{};
      try {
        final ready = <String>[];
        for (final id in part) {
          if (isCancelled?.call() ?? false) {
            return (deleted: deleted, kept: kept);
          }
          final asset = assets[id];
          final copy = asset == null ? null : await _smallCopy(asset);
          if (copy != null) {
            copies[id] = copy;
          }
          if (copy != null || asset?.type == AssetType.video) {
            ready.add(id);
          }
        }
        final same = await _stillTrue(ready, proven, isFirst: deleted == 0, trash: trash);
        if (same == null) {
          return (deleted: deleted, kept: proven.length - deleted);
        }
        if (isCancelled?.call() ?? false) {
          return (deleted: deleted, kept: kept);
        }
        kept += part.length - same.length;
        if (same.isEmpty) {
          continue;
        }
        (:gone, :hidden) = await _remove(same, proven, trash: trash);
        deleted += gone.length;
      } finally {
        // also when something failed: what was made is not left in the app's cache
        for (final MapEntry(key: id, value: copy) in copies.entries) {
          if (!gone.contains(id) || hidden.contains(id)) {
            await _smallCopies.discard(copy);
          } else if (await _smallCopies.keep(copy) case final kept?) {
            await _freed.setCopy(id, kept);
          }
        }
      }
      if (gone.isEmpty) {
        break;
      }
    }
    return (deleted: deleted, kept: kept);
  }

  /// Hide, for photos that left this phone before: their small copies go as well, for good, once Drime was asked that it
  /// still has the original. Returns those of [remoteIds] of which one is still on the phone.
  Future<Set<String>> hideSmallCopies(Iterable<String> remoteIds) async {
    final (:copies, :unclear) = await _smallCopies.look(remoteIds);
    if (copies.isEmpty) {
      return unclear;
    }
    final Set<String> held;
    try {
      held = await _proof.held({for (final (:asset, state: _) in copies) asset.remoteId: asset.checksum});
    } on DrimeException catch (error, stack) {
      _log.warning('Drime could not be asked about the originals of small copies', error, stack);
      return {...unclear, for (final (:asset, state: _) in copies) asset.remoteId};
    }
    final safe = copies.where((copy) => held.contains(copy.asset.remoteId)).toList();
    final left = [
      for (final copy in copies)
        if (!held.contains(copy.asset.remoteId)) copy.asset,
      ...await _smallCopies.remove([
        for (final (:asset, :state) in safe)
          if (state != SmallCopyState.foreign) asset,
      ]),
    ];
    final foreign = {
      for (final (:asset, :state) in safe)
        if (state == SmallCopyState.foreign) asset.copyId!: asset,
    };
    if (foreign.isNotEmpty) {
      final gone = await _assetMediaRepository.deleteAll(foreign.keys.toList(), trash: false);
      await _freed.forgetCopies(gone);
      left.addAll((foreign..removeWhere((id, _) => gone.contains(id))).values);
    }
    return {...unclear, for (final asset in left) asset.remoteId};
  }

  /// Small copies of these items that this app may only remove after Android asked, by their ID in the phone's photos: from
  /// before it was installed again. They can go with [deleteLocalAssets].
  Future<List<String>> foreignSmallCopies(Iterable<String> remoteIds) async => [
    for (final (:asset, :state) in (await _smallCopies.look(remoteIds)).copies)
      if (state == SmallCopyState.foreign) asset.copyId!,
  ];

  /// Delete: into the phone's trash with them, as their photos go to that of Drime. Returns those of [remoteIds] of which
  /// one is still on the phone.
  Future<Set<String>> trashSmallCopies(Iterable<String> remoteIds) async {
    final (:copies, :unclear) = await _smallCopies.look(remoteIds);
    final left = await _smallCopies.remove([for (final copy in copies) copy.asset], trash: true);
    return {...unclear, for (final asset in left) asset.remoteId};
  }

  Future<void> restoreSmallCopies(Iterable<String> remoteIds) => _smallCopies.restore(remoteIds);

  Future<SmallCopy?> _smallCopy(LocalAsset asset) async {
    try {
      return await _smallCopies.make(asset);
    } catch (error, stack) {
      _log.warning('No small copy could be made', error, stack);
      return null;
    }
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

  /// Undo of [deleteLocalAssets]: out of the phone's trash again, with [smallCopies] of [foreignSmallCopies]. false:
  /// Android did not allow it.
  Future<bool> restoreLocalAssets(List<LocalAsset> assets, {List<String> smallCopies = const []}) =>
      _assetMediaRepository.restoreAllFromTrash(assets, pictures: smallCopies);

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
