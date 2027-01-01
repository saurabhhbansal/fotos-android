import 'package:auto_route/auto_route.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart' as beta_asset_service;
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/presentation/pages/search/paginated_search.provider.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_viewer.page.dart';
import 'package:immich_mobile/providers/album_talk.provider.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart' as beta_asset_provider;
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';

final deepLinkServiceProvider = Provider(
  (ref) => DeepLinkService(
    ref.watch(timelineFactoryProvider),
    ref.watch(beta_asset_provider.assetServiceProvider),
    ref.watch(remoteAlbumServiceProvider),
    ref.watch(currentUserProvider),
  ),
);

class DeepLinkService {
  final TimelineFactory _betaTimelineFactory;
  final beta_asset_service.AssetService _betaAssetService;
  final RemoteAlbumService _betaRemoteAlbumService;

  final UserDto? _currentUser;

  /// All Photos as the last link opened it
  TimelineService? _library;

  DeepLinkService(this._betaTimelineFactory, this._betaAssetService, this._betaRemoteAlbumService, this._currentUser);

  Future<PageRouteInfo?> handleScheme(PlatformDeepLink link, WidgetRef ref) async {
    // get everything after the scheme, since Uri cannot parse path
    final intent = link.uri.host;
    final queryParams = link.uri.queryParameters;

    return switch (intent) {
      "search" => _currentUser == null ? null : _buildSearchDeepLink(queryParams['q'] ?? '', ref),
      "backup" => _currentUser == null ? null : const BackupRoute(),
      "memory" => await _buildMemoryDeepLink(queryParams['id'], ref),
      "asset" => await _buildAssetDeepLink(queryParams['id'] ?? '', ref, inLibrary: true),
      "album" => await _buildAlbumDeepLink(queryParams['id'] ?? ''),
      "people" => await _buildPeopleDeepLink(queryParams['id'] ?? '', ref),
      "activity" => await _buildActivityDeepLink(queryParams['albumId'] ?? ''),
      _ => null,
    };
  }

  Future<PageRouteInfo?> handleMyImmichApp(PlatformDeepLink link, WidgetRef ref) async {
    final path = link.uri.path;

    const uuidRegex = r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}';
    final assetRegex = RegExp('/photos/($uuidRegex)');
    final albumRegex = RegExp('/albums/($uuidRegex)');
    final peopleRegex = RegExp('/people/($uuidRegex)');

    if (assetRegex.hasMatch(path)) {
      final assetId = assetRegex.firstMatch(path)?.group(1) ?? '';
      // /albums/<albumId>/photos/<assetId> links carry the album context,
      // which drives the like/comment UI in the viewer
      final albumId = albumRegex.firstMatch(path)?.group(1);
      return _buildAssetDeepLink(assetId, ref, albumId: albumId);
    }
    if (albumRegex.hasMatch(path)) {
      final albumId = albumRegex.firstMatch(path)?.group(1) ?? '';
      return _buildAlbumDeepLink(albumId);
    }
    if (peopleRegex.hasMatch(path)) {
      final peopleId = peopleRegex.firstMatch(path)?.group(1) ?? '';
      return _buildPeopleDeepLink(peopleId, ref);
    }

    return null;
  }

  /// The search page, with the words of the link if there are any
  PageRouteInfo _buildSearchDeepLink(String words, WidgetRef ref) {
    final filter = ref.read(searchPreFilterProvider.notifier)..clear();
    if (words.trim().isNotEmpty) {
      filter.setFilter(
        SearchFilter(
          context: words.trim(),
          people: {},
          location: const .new(),
          camera: const .new(),
          date: const .new(),
          display: const .new(isNotInAlbum: false, isFavorite: false),
          rating: const .new(),
          mediaType: .other,
        ),
      );
    }
    return const TabShellRoute(children: [SearchRoute()]);
  }

  Future<PageRouteInfo?> _buildMemoryDeepLink(String? memoryId, WidgetRef ref) async {
    if (_currentUser == null) {
      return null;
    }
    final all = await ref.read(memoriesProvider.future);
    final memories = memoryId == null ? all : all.where((memory) => memory.id == memoryId).toList();
    return memories.isEmpty ? null : MemoryRoute(memories: memories, memoryIndex: 0);
  }

  /// [inLibrary]: in its place in All Photos, so that the ones before and after it can be swiped to. One that is not
  /// there opens alone.
  Future<PageRouteInfo?> _buildAssetDeepLink(
    String assetId,
    WidgetRef ref, {
    String? albumId,
    bool inLibrary = false,
  }) async {
    final asset = await _betaAssetService.getRemoteAsset(assetId);
    if (asset == null || asset.isLocked) {
      return null;
    }

    if (inLibrary && !asset.isTrashed) {
      if (await _buildLibraryDeepLink(asset, ref) case final route?) {
        return route;
      }
    }

    final album = albumId != null ? await _betaRemoteAlbumService.get(albumId) : null;

    AssetViewer.setAsset(ref, asset);
    return AssetViewerRoute(
      initialIndex: 0,
      timelineService: _betaTimelineFactory.fromAssets([asset], asset.isTrashed ? .trash : .deepLink),
      currentAlbum: album,
    );
  }

  Future<PageRouteInfo?> _buildLibraryDeepLink(BaseAsset asset, WidgetRef ref) async {
    final users = await ref.read(timelineUsersProvider.future);
    await _library?.dispose();
    final library = _library = _betaTimelineFactory.main(
      users,
      showScreenshots: ref.read(appConfigProvider).timeline.showScreenshots,
    );
    final found = await library.find(asset);
    if (found == null) {
      return null;
    }
    AssetViewer.setAsset(ref, found.asset);
    return AssetViewerRoute(initialIndex: found.index, timelineService: library);
  }

  Future<PageRouteInfo?> _buildAlbumDeepLink(String albumId) async {
    final album = await _betaRemoteAlbumService.get(albumId);

    if (album == null) {
      return null;
    }

    return RemoteAlbumRoute(album: album);
  }

  Future<PageRouteInfo?> _buildActivityDeepLink(String albumId) async {
    final album = await _betaRemoteAlbumService.get(albumId);

    if (!canTalk(album)) {
      return null;
    }

    return ActivitiesRoute(album: album);
  }

  Future<PageRouteInfo?> _buildPeopleDeepLink(String personId, WidgetRef ref) async {
    final person = await ref.read(Store.people.byId(personId).future);

    if (person == null) {
      return null;
    }

    return PersonRoute(person: person);
  }
}
