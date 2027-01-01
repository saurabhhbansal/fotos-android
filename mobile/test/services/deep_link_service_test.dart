import 'package:auto_route/auto_route.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/config/app_config.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/deep_link.service.dart';
import 'package:mocktail/mocktail.dart';

class MockTimelineFactory extends Mock implements TimelineFactory {}

class MockAssetService extends Mock implements AssetService {}

class MockRemoteAlbumService extends Mock implements RemoteAlbumService {}

class MockPlatformDeepLink extends Mock implements PlatformDeepLink {}

class MockWidgetRef extends Mock implements WidgetRef {}

class MockAssetViewerStateNotifier extends Mock implements AssetViewerStateNotifier {}

const _assetId = 'aaaaaaaa-1111-2222-3333-bbbbbbbbbbbb';
const _albumId = 'cccccccc-4444-5555-6666-dddddddddddd';
const _memoryId = 'mmmmmmmm-7777-8888-9999-yyyyyyyyyyyy';
const _userId = 'user-1';

final _asset = RemoteAsset(
  id: _assetId,
  name: 'photo.jpg',
  ownerId: _userId,
  checksum: 'checksum-1',
  type: AssetType.image,
  createdAt: DateTime(2026, 6, 12),
  updatedAt: DateTime(2026, 6, 12),
  isEdited: false,
);

final _album = RemoteAlbum(
  id: _albumId,
  name: 'Shared Album',
  ownerId: _userId,
  description: '',
  createdAt: DateTime(2026, 6, 12),
  updatedAt: DateTime(2026, 6, 12),
  isActivityEnabled: true,
  isPinned: false,
  isShared: true,
  order: AlbumAssetOrder.asc,
  assetCount: 1,
  ownerName: 'Owner',
);

final _memory = Memory(
  id: _memoryId,
  kind: MemoryKind.onThisDay,
  year: 2025,
  date: DateTime(2025, 6, 12),
  assets: [_asset],
  cover: _asset,
);
final _other = Memory(id: 'other', kind: MemoryKind.bestOf, date: DateTime(2025), assets: [_asset], cover: _asset);

final _user = UserDto(
  id: _userId,
  email: 'test@immich.app',
  name: 'Test User',
  profileChangedAt: DateTime(2026, 6, 12),
);

void main() {
  late MockTimelineFactory timelineFactory;
  late MockAssetService assetService;
  late MockRemoteAlbumService remoteAlbumService;
  late MockWidgetRef ref;
  late List<TimelineService> createdTimelineServices;
  late DeepLinkService sut;

  setUpAll(() => registerFallbackValue(TimelineOrigin.main));

  setUp(() {
    timelineFactory = MockTimelineFactory();
    assetService = MockAssetService();
    remoteAlbumService = MockRemoteAlbumService();
    ref = MockWidgetRef();
    createdTimelineServices = [];

    when(() => timelineFactory.fromAssets(any(), any())).thenAnswer((invocation) {
      final assets = List<BaseAsset>.from(invocation.positionalArguments[0] as List<BaseAsset>);
      final timelineService = TimelineService((
        assetSource: (index, count) async => assets.skip(index).take(count).toList(),
        bucketSource: () => Stream.value([Bucket(assetCount: assets.length)]),
        origin: invocation.positionalArguments[1] as TimelineOrigin,
      ));
      createdTimelineServices.add(timelineService);
      return timelineService;
    });

    when(() => ref.read(assetViewerProvider.notifier)).thenReturn(MockAssetViewerStateNotifier());

    sut = DeepLinkService(timelineFactory, assetService, remoteAlbumService, _user);

    addTearDown(() async {
      for (final timelineService in createdTimelineServices) {
        await timelineService.dispose();
      }
    });
  });

  PlatformDeepLink link(String path) {
    final deepLink = MockPlatformDeepLink();
    when(() => deepLink.uri).thenReturn(Uri.parse('https://my.immich.app$path'));
    return deepLink;
  }

  test('album photo link carries the album into the viewer route', () async {
    when(() => assetService.getRemoteAsset(_assetId)).thenAnswer((_) async => _asset);
    when(() => remoteAlbumService.get(_albumId)).thenAnswer((_) async => _album);

    final route = await sut.handleMyImmichApp(link('/albums/$_albumId/photos/$_assetId'), ref);

    expect(route, isA<AssetViewerRoute>());
    expect((route!.args! as AssetViewerRouteArgs).currentAlbum, _album);
  });

  test('still opens the viewer when the album cannot be resolved', () async {
    when(() => assetService.getRemoteAsset(_assetId)).thenAnswer((_) async => _asset);
    when(() => remoteAlbumService.get(_albumId)).thenAnswer((_) async => null);

    final route = await sut.handleMyImmichApp(link('/albums/$_albumId/photos/$_assetId'), ref);

    expect(route, isA<AssetViewerRoute>());
    expect((route!.args! as AssetViewerRouteArgs).currentAlbum, isNull);
  });

  test('plain photo link has no album', () async {
    when(() => assetService.getRemoteAsset(_assetId)).thenAnswer((_) async => _asset);

    final route = await sut.handleMyImmichApp(link('/photos/$_assetId'), ref);

    expect(route, isA<AssetViewerRoute>());
    expect((route!.args! as AssetViewerRouteArgs).currentAlbum, isNull);
    verifyNever(() => remoteAlbumService.get(any()));
  });

  test('a photo from the widget opens in its place in All Photos', () async {
    final library = [for (var i = 0; i < 5; i++) _asset.copyWith(id: 'photo-$i', createdAt: DateTime(2026, 6, 10 - i))];
    when(() => assetService.getRemoteAsset('photo-3')).thenAnswer((_) async => library[3]);
    when(() => ref.read(timelineUsersProvider.future)).thenAnswer((_) async => [_userId]);
    when(() => ref.read(appConfigProvider)).thenReturn(const AppConfig());
    when(() => timelineFactory.main(any(), showScreenshots: any(named: 'showScreenshots'))).thenAnswer((_) {
      final timelineService = TimelineService((
        assetSource: (index, count) async => library.skip(index).take(count).toList(),
        bucketSource: () =>
            Stream.value([for (final asset in library) TimeBucket(date: asset.createdAt, assetCount: 1)]),
        origin: TimelineOrigin.main,
      ));
      createdTimelineServices.add(timelineService);
      return timelineService;
    });
    final deepLink = MockPlatformDeepLink();
    when(() => deepLink.uri).thenReturn(Uri.parse('fotos://asset?id=photo-3'));

    final route = await sut.handleScheme(deepLink, ref);

    final args = route!.args! as AssetViewerRouteArgs;
    expect(args.initialIndex, 3);
    expect(args.timelineService.origin, TimelineOrigin.main);
    expect(args.timelineService.totalAssets, 5);
  });

  test('memory scheme link without an id opens the memories', () async {
    when(() => ref.read(memoriesProvider.future)).thenAnswer((_) async => [_memory, _other]);
    final deepLink = MockPlatformDeepLink();
    when(() => deepLink.uri).thenReturn(Uri.parse('immich://memory'));

    final route = await sut.handleScheme(deepLink, ref);

    expect(route, isA<MemoryRoute>());
    expect((route!.args! as MemoryRouteArgs).memories, [_memory, _other]);
  });

  test('memory scheme link with an id opens only the specified memory', () async {
    when(() => ref.read(memoriesProvider.future)).thenAnswer((_) async => [_other, _memory]);
    final deepLink = MockPlatformDeepLink();
    when(() => deepLink.uri).thenReturn(Uri.parse('immich://memory?id=$_memoryId'));

    final route = await sut.handleScheme(deepLink, ref);

    expect(route, isA<MemoryRoute>());
    expect((route!.args! as MemoryRouteArgs).memories, [_memory]);
  });

  test('locked photo link opens nothing', () async {
    when(
      () => assetService.getRemoteAsset(_assetId),
    ).thenAnswer((_) async => _asset.copyWith(visibility: AssetVisibility.locked));

    final route = await sut.handleMyImmichApp(link('/photos/$_assetId'), ref);

    expect(route, isNull);
  });

  test('trashed photo link opens the viewer on a trash timeline', () async {
    when(
      () => assetService.getRemoteAsset(_assetId),
    ).thenAnswer((_) async => _asset.copyWith(deletedAt: DateTime(2026, 6, 13)));

    final route = await sut.handleMyImmichApp(link('/photos/$_assetId'), ref);

    expect(route, isA<AssetViewerRoute>());
    expect((route!.args! as AssetViewerRouteArgs).timelineService.origin, TimelineOrigin.trash);
  });
}
