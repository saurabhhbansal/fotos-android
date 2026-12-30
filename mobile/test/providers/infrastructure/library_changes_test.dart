import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/domain/services/user.service.dart';
import 'package:immich_mobile/infrastructure/repositories/timeline.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/trips.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../medium/repository_context.dart';

class _MockUserService extends Mock implements UserService {}

void main() {
  late MediumRepositoryContext ctx;
  late String userId;

  setUp(() async {
    ctx = MediumRepositoryContext();
    userId = (await ctx.newUser()).id;
  });
  tearDown(() => ctx.dispose());

  Future<void> set(String id, {AssetVisibility visibility = .timeline, DateTime? deletedAt}) =>
      (ctx.db.update(ctx.db.remoteAssetEntity)..where((row) => row.id.equals(id))).write(
        RemoteAssetEntityCompanion(visibility: .new(visibility), deletedAt: .new(deletedAt)),
      );

  Future<void> until(bool Function() isSo, String reason) async {
    for (var i = 0; i < 200 && !isSo(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(isSo(), isTrue, reason: reason);
  }

  ProviderContainer container() {
    final service = _MockUserService();
    when(service.tryGetMyUser).thenReturn(
      UserDto(id: userId, email: 'user@test.dev', name: 'user', memoryEnabled: true, profileChangedAt: DateTime(2026)),
    );
    when(service.watchMyUser).thenAnswer((_) => const Stream.empty());
    final container = ProviderContainer(
      overrides: [
        driftProvider.overrideWithValue(ctx.db),
        currentUserProvider.overrideWith((ref) => CurrentUserProvider(service)),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  group('an open trip', () {
    late StreamController<List<BaseAsset>> updates;
    late TimelineService trip;
    late List<RemoteAsset> photos;

    setUp(() async {
      for (var i = 0; i < 5; i++) {
        await ctx.newRemoteAsset(id: 'photo$i', ownerId: userId, createdAt: DateTime.utc(2026, 5, 10 - i, 12));
      }
      photos = await ctx.db.remoteAssetRepository.getVisible([for (var i = 0; i < 5; i++) 'photo$i']);
      updates = StreamController.broadcast();
      trip = TimelineService(
        TimelineRepository(ctx.db).fromAssetsWithBuckets(photos, TimelineOrigin.place, updates: updates.stream),
      );
      await until(() => trip.totalAssets == 5, 'all are shown');
    });
    tearDown(() async {
      await trip.dispose();
      await updates.close();
    });

    Future<List<String>> shown() async => [
      for (final asset in await trip.loadAssets(0, trip.totalAssets)) (asset as RemoteAsset).id,
    ];

    test('loses a photo that is hidden, archived or deleted at once, and gets it back with Undo', () async {
      expect(await shown(), ['photo0', 'photo1', 'photo2', 'photo3', 'photo4']);

      await set('photo1', visibility: AssetVisibility.locked);
      await until(() => trip.totalAssets == 4, 'hidden');
      expect(await shown(), ['photo0', 'photo2', 'photo3', 'photo4']);

      await set('photo2', visibility: AssetVisibility.archive);
      await until(() => trip.totalAssets == 3, 'archived');
      await set('photo3', deletedAt: DateTime(2026, 6));
      await until(() => trip.totalAssets == 2, 'deleted');
      expect(await shown(), ['photo0', 'photo4']);

      await set('photo1');
      await until(() => trip.totalAssets == 3, 'shown again');
      expect(await shown(), ['photo0', 'photo1', 'photo4']);
    });

    test('takes other photos into the same timeline', () async {
      updates.add([photos.first, photos.last]);
      await until(() => trip.totalAssets == 2, 'replaced');
      expect(await shown(), ['photo0', 'photo4']);
    });
  });

  test('a file that left the phone leaves the list as well', () async {
    final local = await ctx.newLocalAsset();
    final files = await ctx.db.localAssetRepository.getById(local.id);
    final list = TimelineService(TimelineRepository(ctx.db).fromAssetsWithBuckets([files!], TimelineOrigin.category));
    addTearDown(list.dispose);
    await until(() => list.totalAssets == 1, 'shown');

    await (ctx.db.delete(ctx.db.localAssetEntity)..where((row) => row.id.equals(local.id))).go();
    await until(() => list.totalAssets == 0, 'gone');
  });

  test('trips are worked out again: at once without a hidden photo, a little later with new ones', () async {
    Future<void> photo(String id, DateTime date, double lat, double lon, String city) async {
      await ctx.newRemoteAsset(id: id, ownerId: userId, createdAt: date);
      await ctx.db
          .into(ctx.db.remoteExifEntity)
          .insert(
            RemoteExifEntityCompanion.insert(
              assetId: id,
              latitude: .new(lat),
              longitude: .new(lon),
              city: .new(city),
              country: const .new('India'),
            ),
          );
    }

    final start = DateTime.utc(2024);
    for (var week = 0; week < 60; week++) {
      await photo('home$week', start.add(Duration(days: week * 7)), 30.7333, 76.7794, 'Chandigarh');
    }
    for (var i = 0; i < 5; i++) {
      await photo('trip$i', start.add(Duration(days: 31, minutes: i)), 31.6340, 74.8723, 'Amritsar');
    }

    final scope = container();
    var trips = const <Trip>[];
    scope.listen(tripsProvider, (_, next) => trips = next.valueOrNull ?? const []);
    await until(() => trips.length == 1, 'one trip');
    expect(trips.single.assets, hasLength(5));

    final watch = Stopwatch()..start();
    await set('trip2', visibility: AssetVisibility.locked);
    await until(() => trips.single.assets.length == 4, 'the hidden photo is gone');
    expect(trips.single.assets.map((asset) => asset.id), isNot(contains('trip2')));
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)), reason: 'it does not wait until the library is quiet');

    await photo('new', start.add(const Duration(days: 31, minutes: 9)), 31.6340, 74.8723, 'Amritsar');
    await Future<void>.delayed(const Duration(seconds: 3));
    await until(() => trips.single.assets.length == 5, 'the new photo is there');
  });

  test('a hidden photo leaves the list of all memories', () async {
    final memory = await ctx.newMemory(ownerId: userId);
    for (final id in ['a', 'b']) {
      await ctx.newRemoteAsset(id: id, ownerId: userId);
      await ctx.newMemoryAsset(memoryId: memory.id, assetId: id);
    }
    final scope = container();
    var shown = const <String>[];
    scope.listen(allMemoriesProvider(false), (_, next) {
      shown = [
        for (final memory in next.valueOrNull ?? const [])
          for (final asset in memory.assets) asset.id,
      ];
    });
    await until(() => shown.length == 2, 'both');

    await set('a', visibility: AssetVisibility.locked);
    await until(() => shown.length == 1, 'one');
    expect(shown, ['b']);
  });
}
