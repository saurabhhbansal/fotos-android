import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/local_album.service.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/remote_album.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/repositories/album_api_repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';

final localAlbumProvider = StreamProvider<List<LocalAlbum>>(
  (ref) => LocalAlbumService(ref.watch(driftProvider).localAlbumRepository)
      .watchFolders(sortBy: {SortLocalAlbumsBy.newestAsset})
      // An album emptied by freeing up space stays listed while it is excluded, so that this can be undone
      .map((albums) => albums.where((album) => album.assetCount > 0 || album.isExcludedFromTimeline).toList()),
);

final localAlbumThumbnailProvider = FutureProvider.family<BaseAsset?, String>(
  (ref, albumId) => LocalAlbumService(ref.watch(driftProvider).localAlbumRepository).getThumbnail(albumId),
);

final remoteAlbumServiceProvider = Provider<RemoteAlbumService>(
  (ref) => RemoteAlbumService(
    ref.watch(driftProvider).remoteAlbumRepository,
    ref.watch(albumApiRepositoryProvider),
    ref.watch(foregroundUploadServiceProvider),
  ),
);

final remoteAlbumProvider = NotifierProvider<RemoteAlbumNotifier, RemoteAlbumState>(
  RemoteAlbumNotifier.new,
  dependencies: [remoteAlbumServiceProvider],
);

final albumsContainingAssetProvider = FutureProvider.family<List<RemoteAlbum>, String>(
  (ref, assetId) => ref.watch(remoteAlbumServiceProvider).getAlbumsContainingAsset(assetId),
);

/// The shared albums this account may add photos to: its own, and others where the owner allows it
final addableSharedAlbumsProvider = FutureProvider.autoDispose<Set<String>>((ref) async {
  final user = ref.watch(currentUserProvider);
  final albums = ref.watch(remoteAlbumProvider.select((state) => state.albums));
  if (user == null) {
    return const {};
  }

  final service = ref.watch(remoteAlbumServiceProvider);
  return {
    for (final album in albums)
      if (SharedAlbums.isId(album.id) &&
          (album.ownerId == user.id || await service.getUserRole(album.id, user.id) == AlbumUserRole.editor))
        album.id,
  };
});
