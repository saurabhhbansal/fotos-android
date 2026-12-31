import 'dart:async';

import 'package:collection/collection.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/models/albums/album_search.model.dart';
import 'package:immich_mobile/providers/album/album_sort_by_options.provider.dart';
import 'package:immich_mobile/repositories/album_api_repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:logging/logging.dart';

/// Categorizes a heterogeneous asset selection into the candidates that can
/// be added to an album immediately (already on the server) and the local-only
/// candidates that must be uploaded first.
class AlbumAssetCandidates {
  final List<String> remoteAssetIds;
  final List<LocalAsset> localAssetsToUpload;

  const AlbumAssetCandidates({required this.remoteAssetIds, required this.localAssetsToUpload});
}

/// What came of adding photos to an album. `waiting`: they join it once they are backed up. `notBackedUp` and `reason`
/// are about shared albums, which get copies of what Drime has.
typedef AddedToAlbum = ({int added, int waiting, int failed, int notBackedUp, String? reason});

class RemoteAlbumService {
  static final _logger = Logger('RemoteAlbumService');

  final RemoteAlbumRepository _repository;
  final AlbumApiRepository _albumApiRepository;
  final ForegroundUploadService _uploadService;

  const RemoteAlbumService(this._repository, this._albumApiRepository, this._uploadService);

  /// Categorizes a heterogeneous asset selection into already-on-server IDs
  /// and local assets that still need to be uploaded.
  static AlbumAssetCandidates categorizeCandidates(Iterable<BaseAsset> assets) {
    final remoteIds = <String>[];
    final localToUpload = <LocalAsset>[];
    for (final asset in assets) {
      if (asset is RemoteAsset) {
        remoteIds.add(asset.id);
      } else if (asset is LocalAsset) {
        final remoteId = asset.remoteId;
        if (remoteId != null) {
          remoteIds.add(remoteId);
        } else {
          localToUpload.add(asset);
        }
      }
    }
    return AlbumAssetCandidates(remoteAssetIds: remoteIds, localAssetsToUpload: localToUpload);
  }

  Stream<RemoteAlbum?> watchAlbum(String albumId) {
    return _repository.watchAlbum(albumId);
  }

  Future<List<RemoteAlbum>> getAll() {
    return _repository.getAll();
  }

  Future<RemoteAlbum?> get(String albumId) {
    return _repository.get(albumId);
  }

  Future<List<RemoteAlbum>> sortAlbums(
    List<RemoteAlbum> albums,
    AlbumSortMode sortMode, {
    bool isReverse = false,
  }) async {
    // list of albums sorted ascendingly according to the selected sort mode
    final List<RemoteAlbum> sorted = switch (sortMode) {
      AlbumSortMode.created ||
      AlbumSortMode.mostOldest => await _sortByAssetDate(albums, aggregation: AssetDateAggregation.start),
      AlbumSortMode.title => albums.sortedBy((album) => album.name),
      AlbumSortMode.lastModified ||
      AlbumSortMode.mostRecent => await _sortByAssetDate(albums, aggregation: AssetDateAggregation.end),
      AlbumSortMode.assetCount => albums.sortedBy((album) => album.assetCount),
    };
    final effectiveOrder = isReverse ? sortMode.defaultOrder.reverse() : sortMode.defaultOrder;

    final ordered = effectiveOrder == SortOrder.asc ? sorted : sorted.reversed;

    return ordered.sortedBy((album) => album.isPinned ? 0 : 1);
  }

  List<RemoteAlbum> searchAlbums(
    List<RemoteAlbum> albums,
    String query,
    String? userId, [
    QuickFilterMode filterMode = QuickFilterMode.all,
  ]) {
    final lowerQuery = query.toLowerCase();
    List<RemoteAlbum> filtered = albums;

    // Apply text search filter
    if (query.isNotEmpty) {
      filtered = filtered
          .where(
            (album) =>
                album.name.toLowerCase().contains(lowerQuery) || album.description.toLowerCase().contains(lowerQuery),
          )
          .toList();
    }

    if (userId != null) {
      switch (filterMode) {
        case QuickFilterMode.myAlbums:
          filtered = filtered.where((album) => album.ownerId == userId && !SharedAlbums.isId(album.id)).toList();
        case QuickFilterMode.shared:
          filtered = filtered.where((album) => album.ownerId != userId || SharedAlbums.isId(album.id)).toList();
        case QuickFilterMode.all:
          break;
      }
    }

    return filtered;
  }

  Future<RemoteAlbum> createAlbum({
    required String title,
    required UserDto owner,
    required List<String> assetIds,
    String? description,
  }) async {
    final album = await _albumApiRepository.createDriftAlbum(
      title,
      owner,
      description: description,
      assetIds: assetIds,
    );
    await _repository.create(album, assetIds);

    return album;
  }

  Future<RemoteAlbum> updateAlbum(
    String albumId, {
    String? name,
    String? description,
    String? thumbnailAssetId,
    bool? isActivityEnabled,
    bool? isPinned,
    AlbumAssetOrder? order,
  }) async {
    final owner = await _repository.getOwner(albumId);
    final updatedAlbum = await _albumApiRepository.updateAlbum(
      albumId,
      owner,
      name: name,
      description: description,
      thumbnailAssetId: thumbnailAssetId,
      isActivityEnabled: isActivityEnabled,
      isPinned: isPinned,
      order: order,
    );

    // Update the local database
    await _repository.updateAlbum(updatedAlbum);

    return updatedAlbum;
  }

  Future<void> setExcludedFromTimeline(String albumId, bool isExcluded) async {
    await _albumApiRepository.setExcludedFromTimeline(albumId, isExcluded);
    await _repository.setExcludedFromTimeline(albumId, isExcluded);
  }

  Stream<(DateTime, DateTime)> watchDateRange(String albumId) {
    return _repository.watchDateRange(albumId);
  }

  Future<List<UserDto>> getSharedUsers(String albumId) {
    return _repository.getSharedUsers(albumId);
  }

  Future<AlbumUserRole?> getUserRole(String albumId, String userId) {
    return _repository.getUserRole(albumId, userId);
  }

  Future<List<RemoteAsset>> getAssets(String albumId) {
    return _repository.getAssets(albumId);
  }

  Future<({int added, int failed})> addAssets({required String albumId, required List<String> assetIds}) async {
    final album = await _albumApiRepository.addAssets(albumId, assetIds);

    // a shared album gets copies, which come with the next sync
    if (!SharedAlbums.isId(albumId)) {
      await _repository.addAssets(albumId, album.added);
    }

    return (added: album.added.length, failed: album.failed.length);
  }

  /// Puts photos of this phone into an album of the library before Drime has them: they wait for the album, also after
  /// the app was closed, and join it when they are backed up, whoever sends them. They are sent now.
  Future<int> addWaiting({
    required String albumId,
    required UserDto uploader,
    required List<LocalAsset> assets,
    UploadCallbacks uploadCallbacks = const UploadCallbacks(),
    Completer<void>? cancelToken,
  }) async {
    var addedCount = 0;
    final byId = {for (final asset in assets) asset.id: asset};
    final adding = <Future<void>>[];
    Future<void> join(String localId, String remoteId) async {
      try {
        addedCount += await linkUploadedAssetToAlbum(albumId, remoteId, uploader, byId[localId]!);
        await _repository.removeWishes(albumId, assetIds: [localId]);
      } catch (error, stack) {
        _logger.warning('Uploaded asset $remoteId could not join album $albumId yet', error, stack);
      }
    }

    await _uploadService.uploadManual(
      assets,
      callbacks: _guarded(uploadCallbacks, onSuccess: (localId, remoteId) => adding.add(join(localId, remoteId))),
      cancelToken: cancelToken,
    );
    await Future.wait(adding);
    return addedCount;
  }

  Future<void> addWishes(String albumId, Iterable<LocalAsset> assets) => _repository.addWishes(albumId, assets);

  Future<void> removeWishes(String albumId, Iterable<String> assetIds) =>
      _repository.removeWishes(albumId, assetIds: assetIds);

  Stream<List<LocalAsset>> watchWishes(String albumId) => _repository.watchWishes(albumId);

  /// Puts copies into an album shared through Drime. What is only on this phone is backed up first, then all go in
  /// together, so that the album's notes are written once.
  Future<AddedToAlbum> addToShared({
    required String albumId,
    required AlbumAssetCandidates candidates,
    void Function(int done, int total)? progress,
    Completer<void>? cancelToken,
  }) async {
    final ids = [...candidates.remoteAssetIds];
    final total = ids.length + candidates.localAssetsToUpload.length;
    if (candidates.localAssetsToUpload.isNotEmpty) {
      await _uploadService.uploadManual(
        candidates.localAssetsToUpload,
        callbacks: _guarded(const UploadCallbacks(), onSuccess: (_, remoteId) => ids.add(remoteId)),
        cancelToken: cancelToken,
      );
    }
    final notBackedUp = total - ids.length;
    if (ids.isEmpty) {
      return (added: 0, waiting: 0, failed: 0, notBackedUp: notBackedUp, reason: null);
    }
    final result = await DrimeService.instance.addShared(
      albumId,
      ids,
      progress: (done, _) => progress?.call(done, total),
    );
    return (added: result.added, waiting: 0, failed: result.failed, notBackedUp: notBackedUp, reason: result.reason);
  }

  /// Runs [onSuccess] besides [callbacks], none of which can break the upload.
  UploadCallbacks _guarded(
    UploadCallbacks callbacks, {
    required void Function(String localId, String remoteId) onSuccess,
  }) => UploadCallbacks(
    onProgress: (localId, filename, bytes, totalBytes) => _runUploadCallback(
      'Upload progress callback failed for $localId',
      () => callbacks.onProgress?.call(localId, filename, bytes, totalBytes),
    ),
    onICloudProgress: (localId, progress) => _runUploadCallback(
      'iCloud progress callback failed for $localId',
      () => callbacks.onICloudProgress?.call(localId, progress),
    ),
    onError: (localId, errorMessage) => _runUploadCallback(
      'Upload error callback failed for $localId',
      () => callbacks.onError?.call(localId, errorMessage),
    ),
    onSuccess: (localId, remoteId) {
      _runUploadCallback(
        'Upload success callback failed for $localId',
        () => callbacks.onSuccess?.call(localId, remoteId),
      );
      _runUploadCallback('Could not go on with $localId', () => onSuccess(localId, remoteId));
    },
  );

  void _runUploadCallback(String message, void Function() callback) {
    try {
      callback();
    } catch (error, stack) {
      _logger.warning(message, error, stack);
    }
  }

  /// Links a freshly-uploaded asset to an album, ensuring the local DB
  /// reflects the change without waiting for the next sync. We call the API
  /// (server is the source of truth), then upsert a placeholder
  /// `remote_asset_entity` row from the local source so the FK-protected
  /// junction insert succeeds. Sync overwrites the placeholder later with
  /// the authoritative server data.
  Future<int> linkUploadedAssetToAlbum(String albumId, String remoteId, UserDto uploader, LocalAsset source) async {
    final result = await _albumApiRepository.addAssets(albumId, [remoteId]);
    if (result.added.isEmpty) {
      return 0;
    }

    await _repository.upsertRemoteAssetStub(remoteId: remoteId, ownerId: uploader.id, source: source);
    if (!SharedAlbums.isId(albumId)) {
      await _repository.addAssets(albumId, result.added);
    }
    return result.added.length;
  }

  Future<void> deleteAlbum(String albumId) async {
    await _albumApiRepository.deleteAlbum(albumId);

    await _repository.removeWishes(albumId);
    await _repository.deleteAlbum(albumId);
  }

  Future<void> addUsers({required String albumId, required List<String> userIds}) async {
    await _albumApiRepository.addUsers(albumId, userIds);

    return _repository.addUsers(albumId, userIds);
  }

  Future<void> removeUser(String albumId, {required String userId}) async {
    await _albumApiRepository.removeUser(albumId, userId: userId);

    return _repository.removeUser(albumId, userId: userId);
  }

  Future<void> setActivityStatus(String albumId, bool enabled) async {
    await _albumApiRepository.setActivityStatus(albumId, enabled);

    return _repository.setActivityStatus(albumId, enabled);
  }

  Future<int> getCount() {
    return _repository.getCount();
  }

  Future<List<RemoteAlbum>> getAlbumsContainingAsset(String assetId) {
    return _repository.getAlbumsContainingAsset(assetId);
  }

  Future<List<RemoteAlbum>> _sortByAssetDate(
    List<RemoteAlbum> albums, {
    required AssetDateAggregation aggregation,
  }) async {
    if (albums.isEmpty) {
      return [];
    }

    final albumIds = albums.map((e) => e.id).toList();
    final sortedIds = await _repository.getSortedAlbumIds(albumIds, aggregation: aggregation);

    final albumMap = Map<String, RemoteAlbum>.fromEntries(albums.map((a) => MapEntry(a.id, a)));

    final sortedAlbums = sortedIds.map((id) => albumMap[id]).whereType<RemoteAlbum>().toList();

    if (sortedAlbums.length < albums.length) {
      final returnedIdSet = sortedIds.toSet();
      final emptyAlbums = albums.where((a) => !returnedIdSet.contains(a.id));
      sortedAlbums.addAll(emptyAlbums);
    }

    return sortedAlbums;
  }

  Future<int> removeAssets({required String albumId, required List<String> assetIds}) async {
    final result = await _albumApiRepository.removeAssets(albumId, assetIds);
    await _repository.removeAssets(albumId, result.removed);
    return result.removed.length;
  }
}
