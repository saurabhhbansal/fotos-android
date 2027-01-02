import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';
import '../../service.mocks.dart';
import '../../unit/factories/local_asset_factory.dart';

void main() {
  late LocalSyncService sut;
  late LocalAlbumRepository mockLocalAlbumRepository;
  late MockNativeSyncApi mockNativeSyncApi;
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;

    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db));
  });

  tearDownAll(() async {
    debugDefaultTargetPlatformOverride = null;
    await Store.clear();
    await db.close();
  });

  setUp(() async {
    mockLocalAlbumRepository = MockLocalAlbumRepository();
    mockNativeSyncApi = MockNativeSyncApi();

    when(() => mockNativeSyncApi.shouldFullSync()).thenAnswer((_) async => false);
    when(() => mockNativeSyncApi.getMediaChanges()).thenAnswer(
      (_) async => SyncDelta(hasChanges: false, updates: const [], deletes: const [], assetAlbums: const {}),
    );

    sut = LocalSyncService(localAlbumRepository: mockLocalAlbumRepository, nativeSyncApi: mockNativeSyncApi);
  });

  group('LocalSyncService - fullSync media changes', () {
    setUp(() {
      when(() => mockNativeSyncApi.getAlbums()).thenAnswer((_) async => []);
      when(() => mockLocalAlbumRepository.lookForGone(any())).thenAnswer((_) async {});
      when(() => mockLocalAlbumRepository.getAll(sortBy: any(named: 'sortBy'))).thenAnswer((_) async => []);
      when(() => mockNativeSyncApi.checkpointSync()).thenAnswer((_) async {});
      when(
        () => mockLocalAlbumRepository.processDelta(
          updates: any(named: 'updates'),
          deletes: any(named: 'deletes'),
          assetAlbums: any(named: 'assetAlbums'),
        ),
      ).thenAnswer((_) async {});
    });

    test('applies media changes before the checkpoint when one is valid', () async {
      when(() => mockNativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async => SyncDelta(hasChanges: true, updates: const [], deletes: const ['asset-1'], assetAlbums: const {}),
      );

      await sut.fullSync();

      verifyInOrder([
        () => mockLocalAlbumRepository.processDelta(
          updates: any(named: 'updates'),
          deletes: ['asset-1'],
          assetAlbums: any(named: 'assetAlbums'),
        ),
        () => mockNativeSyncApi.checkpointSync(),
      ]);
    });

    test('skips media changes without a valid checkpoint', () async {
      when(() => mockNativeSyncApi.shouldFullSync()).thenAnswer((_) async => true);

      await sut.fullSync();

      verifyNever(() => mockNativeSyncApi.getMediaChanges());
      verify(() => mockNativeSyncApi.checkpointSync()).called(1);
    });
  });

  group('LocalSyncService - PlatformAsset conversion', () {
    test('toLocalAsset uses correct updatedAt timestamp', () {
      final platformAsset = PlatformAsset(
        id: 'test-id',
        name: 'test.jpg',
        type: AssetType.image.index,
        durationMs: 0,
        orientation: 0,
        isFavorite: false,
        createdAt: 1700000000,
        updatedAt: 1732000000,
        playbackStyle: PlatformAssetPlaybackStyle.image,
      );

      final localAsset = platformAsset.toLocalAsset();

      expect(localAsset.createdAt.millisecondsSinceEpoch ~/ 1000, 1700000000);
      expect(localAsset.updatedAt.millisecondsSinceEpoch ~/ 1000, 1732000000);
      expect(localAsset.updatedAt, isNot(localAsset.createdAt));
    });
  });

  group('assetsEqual - Android', () {
    test('ignores fields not from local sync', () {
      final fromDevice = LocalAssetFactory.create();
      final fromDb = fromDevice.copyWith(checksum: 'checksum', remoteId: 'remote', cloudId: 'cloud');

      expect(fromDb == fromDevice, isFalse);
      expect(sut.assetsEqual(fromDb, fromDevice), isTrue);
    });

    test('updates on size change', () {
      final asset = LocalAssetFactory.create().copyWith(size: 123);
      expect(sut.assetsEqual(asset, asset.copyWith(size: 1234)), isFalse);
    });

    test('updates on dimension change', () {
      final asset = LocalAssetFactory.create().copyWith(width: 12, height: 34);
      expect(sut.assetsEqual(asset, asset.copyWith(width: 34, height: 12)), isFalse);
    });

    test('updates on modified time change', () {
      final asset = LocalAssetFactory.create();
      expect(sut.assetsEqual(asset, asset.copyWith(updatedAt: asset.updatedAt.add(const .new(seconds: 1)))), isFalse);
    });
  });
}
