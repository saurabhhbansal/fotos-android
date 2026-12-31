// ignore_for_file: use-ref-and-state-synchronously

import 'dart:async';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/models/albums/album_search.model.dart';
import 'package:immich_mobile/providers/album/album_sort_by_options.provider.dart';
import 'package:immich_mobile/providers/album/pending_album_uploads.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/asset_upload_progress.provider.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:logging/logging.dart';

part 'remote_album.provider.freezed.dart';

@Freezed(toStringOverride: false)
abstract class RemoteAlbumState with _$RemoteAlbumState {
  const RemoteAlbumState._();

  const factory RemoteAlbumState({required List<RemoteAlbum> albums}) = _RemoteAlbumState;

  // Explicitly don't log albums
  @override
  String toString() => 'RemoteAlbumState(albums: ${albums.length})';
}

class RemoteAlbumNotifier extends Notifier<RemoteAlbumState> {
  late RemoteAlbumService _remoteAlbumService;
  final _logger = Logger('RemoteAlbumNotifier');

  @override
  RemoteAlbumState build() {
    _remoteAlbumService = ref.read(remoteAlbumServiceProvider);
    return const RemoteAlbumState(albums: []);
  }

  Future<List<RemoteAlbum>> _getAll() async {
    try {
      final albums = await _remoteAlbumService.getAll();
      state = state.copyWith(albums: albums);
      return albums;
    } catch (error, stack) {
      _logger.severe('Failed to fetch albums', error, stack);
      rethrow;
    }
  }

  Future<void> refresh() async {
    await _getAll();
  }

  List<RemoteAlbum> searchAlbums(
    List<RemoteAlbum> albums,
    String query,
    String? userId, [
    QuickFilterMode filterMode = QuickFilterMode.all,
  ]) {
    return _remoteAlbumService.searchAlbums(albums, query, userId, filterMode);
  }

  Future<List<RemoteAlbum>> sortAlbums(
    List<RemoteAlbum> albums,
    AlbumSortMode sortMode, {
    bool isReverse = false,
  }) async {
    return await _remoteAlbumService.sortAlbums(albums, sortMode, isReverse: isReverse);
  }

  Future<RemoteAlbum?> createAlbum({
    required String title,
    String? description,
    List<String> assetIds = const [],
  }) async {
    try {
      final currentUser = ref.read(currentUserProvider);
      if (currentUser == null) {
        throw Exception('User not logged in');
      }

      final album = await _remoteAlbumService.createAlbum(
        title: title,
        owner: currentUser,
        description: description,
        assetIds: assetIds,
      );

      state = state.copyWith(albums: [...state.albums, album]);

      return album;
    } catch (error, stack) {
      _logger.severe('Failed to create album', error, stack);
      rethrow;
    }
  }

  /// Creates an album from a heterogeneous asset selection. Already-remote
  /// assets seed the album immediately; local-only assets are uploaded in the
  /// background and linked one-by-one as each upload completes.
  /// An empty album that is shared through Drime. The app knows it after the next sync.
  Future<RemoteAlbum> createShared(String name) async {
    final answer = await DrimeService.instance.call('share', {'action': 'create', 'name': name});
    await ref.read(backgroundSyncProvider).syncRemote();
    await refresh();
    return await _remoteAlbumService.get('${answer['album']}') ??
        (throw const DrimeException(404, 'This shared album is no longer available.'));
  }

  Future<RemoteAlbum?> createAlbumWithAssets({
    required String title,
    String? description,
    Iterable<BaseAsset> assets = const [],
  }) async {
    try {
      final currentUser = ref.read(currentUserProvider);
      if (currentUser == null) {
        throw Exception('User not logged in');
      }

      final candidates = RemoteAlbumService.categorizeCandidates(assets);
      final album = await _remoteAlbumService.createAlbum(
        title: title,
        owner: currentUser,
        description: description,
        assetIds: candidates.remoteAssetIds,
      );

      state = state.copyWith(albums: [...state.albums, album]);

      if (candidates.localAssetsToUpload.isNotEmpty) {
        await addToAlbum(album.id, candidates.localAssetsToUpload);
      }

      return album;
    } catch (error, stack) {
      _logger.severe('Failed to create album with assets', error, stack);
      rethrow;
    }
  }

  Future<RemoteAlbum?> updateAlbum(
    String albumId, {
    String? name,
    String? description,
    String? thumbnailAssetId,
    bool? isActivityEnabled,
    bool? isPinned,
    AlbumAssetOrder? order,
  }) async {
    try {
      final updatedAlbum = await _remoteAlbumService.updateAlbum(
        albumId,
        name: name,
        description: description,
        thumbnailAssetId: thumbnailAssetId,
        isActivityEnabled: isActivityEnabled,
        isPinned: isPinned,
        order: order,
      );

      final updatedAlbums = state.albums.map((album) {
        return album.id == albumId ? updatedAlbum : album;
      }).toList();

      state = state.copyWith(albums: updatedAlbums);

      return updatedAlbum;
    } catch (error, stack) {
      _logger.severe('Failed to update album', error, stack);
      rethrow;
    }
  }

  Future<RemoteAlbum?> toggleAlbumOrder(String albumId) async {
    final currentAlbum = state.albums.firstWhere((album) => album.id == albumId);

    final newOrder = currentAlbum.order == AlbumAssetOrder.asc ? AlbumAssetOrder.desc : AlbumAssetOrder.asc;

    return updateAlbum(albumId, order: newOrder);
  }

  Future<void> setExcludedFromTimeline(String albumId, bool isExcluded) async {
    await _remoteAlbumService.setExcludedFromTimeline(albumId, isExcluded);

    final updatedAlbums = state.albums
        .map((album) => album.id == albumId ? album.copyWith(isExcludedFromTimeline: isExcluded) : album)
        .toList();
    state = state.copyWith(albums: updatedAlbums);
  }

  Future<void> deleteAlbum(String albumId) async {
    await _remoteAlbumService.deleteAlbum(albumId);

    final updatedAlbums = state.albums.where((album) => album.id != albumId).toList();
    state = state.copyWith(albums: updatedAlbums);
  }

  Future<List<RemoteAsset>> getAssets(String albumId) {
    return _remoteAlbumService.getAssets(albumId);
  }

  /// What is in Drime joins the album now. What is only on this phone waits for it ([RemoteAlbumService.addWaiting]) and is
  /// sent in the background; a shared album needs its copies first, which `progress` is about.
  Future<AddedToAlbum> addToAlbum(
    String albumId,
    Iterable<BaseAsset> assets, {
    void Function(int done, int total)? progress,
  }) async {
    final candidates = RemoteAlbumService.categorizeCandidates(assets);
    if (SharedAlbums.isId(albumId)) {
      return _remoteAlbumService.addToShared(albumId: albumId, candidates: candidates, progress: progress);
    }
    final waiting = candidates.localAssetsToUpload;
    if (waiting.isNotEmpty) {
      await _remoteAlbumService.addWishes(albumId, waiting);
      unawaited(_send(albumId, waiting));
    }
    var result = (added: 0, failed: 0);
    if (candidates.remoteAssetIds.isNotEmpty) {
      result = await _remoteAlbumService.addAssets(albumId: albumId, assetIds: candidates.remoteAssetIds);
      if (result.added > 0) {
        await _refreshAlbumInState(albumId);
      }
    }
    return (added: result.added, waiting: waiting.length, failed: result.failed, notBackedUp: 0, reason: null);
  }

  /// Sends photos that wait for an album. Those that fail keep waiting.
  Future<void> _send(String albumId, List<LocalAsset> assets) async {
    final currentUser = ref.read(currentUserProvider);
    if (currentUser == null) {
      return;
    }
    final pending = ref.read(pendingAlbumUploadsProvider(albumId).notifier)..enqueue(assets);
    final overlay = ref.read(assetUploadProgressProvider.notifier);
    final cancelToken = Completer<void>();
    ref.read(manualUploadCancelTokenProvider.notifier).state = cancelToken;
    try {
      final added = await _remoteAlbumService.addWaiting(
        albumId: albumId,
        uploader: currentUser,
        assets: assets,
        cancelToken: cancelToken,
        uploadCallbacks: UploadCallbacks(
          onProgress: (localAssetId, _, bytes, totalBytes) {
            final progress = totalBytes > 0 ? bytes / totalBytes : 0.0;
            pending.updateProgress(localAssetId, progress);
            overlay.setProgress(localAssetId, progress);
          },
          onSuccess: (localAssetId, _) {
            pending.remove(localAssetId);
            overlay.remove(localAssetId);
          },
          onError: (localAssetId, _) {
            pending.markFailed(localAssetId);
            overlay.setError(localAssetId);
          },
        ),
      );
      if (added > 0) {
        await _refreshAlbumInState(albumId);
      }
    } catch (error, stack) {
      _logger.severe('Failed to send photos for album $albumId', error, stack);
    } finally {
      pending.clear();
      Future.delayed(const Duration(seconds: 2), overlay.clear);
      if (ref.read(manualUploadCancelTokenProvider) == cancelToken) {
        ref.read(manualUploadCancelTokenProvider.notifier).state = null;
      }
    }
  }

  /// Photos that still wait for their backup don't join the album any more.
  Future<void> stopWaiting(String albumId, Iterable<String> localIds) =>
      _remoteAlbumService.removeWishes(albumId, localIds);

  /// Re-reads a single album from the local DB and replaces it in [state] so
  /// that views bound to the album list (counts, thumbnails) reflect the
  /// latest junction-table changes without a full `refresh()`.
  Future<void> _refreshAlbumInState(String albumId) async {
    final updated = await _remoteAlbumService.get(albumId);
    if (updated == null) {
      return;
    }

    state = state.copyWith(albums: state.albums.map((album) => album.id == albumId ? updated : album).toList());
  }

  Future<void> addUsers(String albumId, List<String> userIds) {
    return _remoteAlbumService.addUsers(albumId: albumId, userIds: userIds);
  }

  Future<void> removeUser(String albumId, String userId) {
    return _remoteAlbumService.removeUser(albumId, userId: userId);
  }

  Future<void> leaveAlbum(String albumId, {required String userId}) async {
    await _remoteAlbumService.removeUser(albumId, userId: userId);

    final updatedAlbums = state.albums.where((album) => album.id != albumId).toList();
    state = state.copyWith(albums: updatedAlbums);
  }

  Future<void> setActivityStatus(String albumId, bool enabled) {
    return _remoteAlbumService.setActivityStatus(albumId, enabled);
  }
}

/// Photos of this phone that join an album once they are backed up, with how far that is
final waitingForAlbumProvider = Provider.autoDispose.family<List<PendingAlbumUpload>, String>((ref, albumId) {
  final sending = ref.watch(pendingAlbumUploadsProvider(albumId));
  final waiting = ref.watch(_wishesProvider(albumId)).valueOrNull ?? const [];
  final known = {for (final entry in sending) entry.asset.id};
  return [
    ...sending,
    for (final asset in waiting)
      if (!known.contains(asset.id)) PendingAlbumUpload(asset: asset, waits: true),
  ];
});

final _wishesProvider = StreamProvider.autoDispose.family<List<LocalAsset>, String>(
  (ref, albumId) => ref.watch(remoteAlbumServiceProvider).watchWishes(albumId),
);

final remoteAlbumDateRangeProvider = StreamProvider.autoDispose.family<(DateTime, DateTime), String>((ref, albumId) {
  final service = ref.watch(remoteAlbumServiceProvider);
  return service.watchDateRange(albumId);
});

final remoteAlbumSharedUsersProvider = FutureProvider.autoDispose.family<List<UserDto>, String>((ref, albumId) async {
  final link = ref.keepAlive();
  ref.onDispose(() => link.close());
  final service = ref.watch(remoteAlbumServiceProvider);
  return service.getSharedUsers(albumId);
});

final canEditAlbumProvider = FutureProvider.autoDispose.family<bool, String>((ref, albumId) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) {
    return false;
  }

  final role = await ref.watch(remoteAlbumServiceProvider).getUserRole(albumId, user.id);
  return role == AlbumUserRole.owner || role == AlbumUserRole.editor;
});
