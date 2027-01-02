import 'package:async/async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/partner.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_stream.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/timeline.repository.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:openapi/api.dart';

import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late TimelineRepository sut;

  setUpAll(() async {
    await initializeDateFormatting();
  });

  setUp(() {
    ctx = MediumRepositoryContext();
    sut = TimelineRepository(ctx.db);
  });

  tearDown(() async {
    await ctx.dispose();
  });

  group('remoteAlbum assets', () {
    test('no duplicate assets when identical checksum appears in multiple local asset rows', () async {
      // Regression check for #23273: a LEFT OUTER JOIN on checksum would fan out and create duplicates
      // happens when same photo exists in multiple albums on device
      final user = await ctx.newUser();
      const checksum = 'yolo';
      final album = await ctx.newRemoteAlbum(ownerId: user.id);
      final remoteAsset = await ctx.newRemoteAsset(ownerId: user.id, checksum: checksum);
      await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: remoteAsset.id);

      final localAsset1 = await ctx.newLocalAsset(checksum: checksum);
      final localAsset2 = await ctx.newLocalAsset(checksum: checksum);

      final query = sut.remoteAlbum(album.id, .day);

      final buckets = await query.bucketSource().first;
      expect(buckets, hasLength(1));
      expect(buckets.single.assetCount, 1);

      final assets = await query.assetSource(0, 10);
      expect(assets, hasLength(1));
      expect((assets.first as RemoteAsset).id, remoteAsset.id);
      expect([localAsset1.id, localAsset2.id], contains((assets.first as RemoteAsset).localId));
    });

    test('orders shifted album assets in both directions and keeps normal asset order (#28852)', () async {
      final user = await ctx.newUser();
      final descendingAlbum = await ctx.newRemoteAlbum(ownerId: user.id, order: .desc);
      final ascendingAlbum = await ctx.newRemoteAlbum(ownerId: user.id, order: .asc);
      final shiftedLater = await ctx.newRemoteAsset(
        ownerId: user.id,
        createdAt: DateTime.utc(2024, 9, 2, 12),
        localDateTime: DateTime.utc(2024, 9, 3, 12),
      );
      final shiftedEarlier = await ctx.newRemoteAsset(
        ownerId: user.id,
        createdAt: DateTime.utc(2024, 9, 3, 12),
        localDateTime: DateTime.utc(2024, 9, 2, 12),
      );
      final normalLater = await ctx.newRemoteAsset(
        ownerId: user.id,
        createdAt: DateTime.utc(2024, 9, 4, 14),
        localDateTime: DateTime.utc(2024, 9, 4, 14),
      );
      final normalEarlier = await ctx.newRemoteAsset(
        ownerId: user.id,
        createdAt: DateTime.utc(2024, 9, 4, 12),
        localDateTime: DateTime.utc(2024, 9, 4, 12),
      );
      final seeded = [shiftedLater, shiftedEarlier, normalLater, normalEarlier];
      for (final asset in seeded) {
        await ctx.newRemoteAlbumAsset(albumId: descendingAlbum.id, assetId: asset.id);
        await ctx.newRemoteAlbumAsset(albumId: ascendingAlbum.id, assetId: asset.id);
      }

      final descending = sut.remoteAlbum(descendingAlbum.id, .day);
      final ascending = sut.remoteAlbum(ascendingAlbum.id, .day);

      final buckets = await descending.bucketSource().first;
      expect(buckets, hasLength(3));
      expect(buckets.map((bucket) => bucket.assetCount), [2, 1, 1]);

      final descendingAssets = await descending.assetSource(0, 10);
      expect(descendingAssets.map((asset) => (asset as RemoteAsset).id), [
        normalLater.id,
        normalEarlier.id,
        shiftedLater.id,
        shiftedEarlier.id,
      ]);

      final ascendingAssets = await ascending.assetSource(0, 10);
      expect(ascendingAssets.map((asset) => (asset as RemoteAsset).id), [
        shiftedEarlier.id,
        shiftedLater.id,
        normalEarlier.id,
        normalLater.id,
      ]);
    });
  });

  group('person assets', () {
    test('includes partner assets even when the partner is not shown in the timeline', () async {
      final user = await ctx.newUser();
      final partner = await ctx.newUser();
      final stranger = await ctx.newUser();
      await ctx.newPartner(sharedById: partner.id, sharedWithId: user.id, inTimeline: false);

      final person = await ctx.newPerson(ownerId: user.id);
      final partnerAsset = await ctx.newRemoteAsset(ownerId: partner.id);
      final strangerAsset = await ctx.newRemoteAsset(ownerId: stranger.id);
      await ctx.newFace(assetId: partnerAsset.id, personId: person.id);
      await ctx.newFace(assetId: strangerAsset.id, personId: person.id);

      final assets = await sut.person(user.id, person.id, .day).assetSource(0, 10);
      expect(assets.map((a) => (a as RemoteAsset).id), [partnerAsset.id]);
    });

    test('does not duplicate an asset that has multiple face records for the same person', () async {
      // Regression check for #26723: an INNER JOIN between remote_asset_entity and asset_face_entity
      // fanned out one asset into N rows when N face records pointed at the same (asset, person) pair
      final user = await ctx.newUser();
      final asset = await ctx.newRemoteAsset(ownerId: user.id);

      final person = await ctx.newPerson(ownerId: user.id);
      await ctx.newFace(assetId: asset.id, personId: person.id);
      await ctx.newFace(assetId: asset.id, personId: person.id);

      final query = sut.person(user.id, person.id, .day);

      final buckets = await query.bucketSource().first;
      expect(buckets, hasLength(1));
      expect(buckets.single.assetCount, 1);

      final assets = await query.assetSource(0, 10);
      expect(assets, hasLength(1));
      expect((assets.first as RemoteAsset).id, asset.id);
    });

    test('orders shifted person assets by effective date (#28852)', () async {
      final user = await ctx.newUser();
      final person = await ctx.newPerson(ownerId: user.id);
      final shiftedLater = await ctx.newRemoteAsset(
        ownerId: user.id,
        createdAt: DateTime.utc(2024, 9, 2, 12),
        localDateTime: DateTime.utc(2024, 9, 3, 12),
      );
      final shiftedEarlier = await ctx.newRemoteAsset(
        ownerId: user.id,
        createdAt: DateTime.utc(2024, 9, 3, 12),
        localDateTime: DateTime.utc(2024, 9, 2, 12),
      );
      await ctx.newFace(assetId: shiftedLater.id, personId: person.id);
      await ctx.newFace(assetId: shiftedEarlier.id, personId: person.id);

      final query = sut.person(user.id, person.id, .day);

      final buckets = await query.bucketSource().first;
      expect(buckets, hasLength(2));

      final assets = await query.assetSource(0, 10);
      expect(assets.map((asset) => (asset as RemoteAsset).id), [shiftedLater.id, shiftedEarlier.id]);
    });
  });

  group('place assets', () {
    const city = 'Paris';
    late String userId;
    late String otherUserId;

    setUp(() async {
      userId = (await ctx.newUser()).id;
      otherUserId = (await ctx.newUser()).id;
    });

    Future<String> newPlaceAsset({required String ownerId}) async {
      final asset = await ctx.newRemoteAsset(ownerId: ownerId);
      await ctx.newRemoteExif(assetId: asset.id, city: city);
      return asset.id;
    }

    Future<String> newSharedAlbum({required String ownerId, required String assetId}) async {
      final album = await ctx.newRemoteAlbum(ownerId: ownerId);
      await RemoteAlbumRepository(ctx.db).addUsers(album.id, [userId]);
      await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: assetId);
      return album.id;
    }

    Future<void> leaveAlbum(String albumId) async {
      await RemoteAlbumRepository(ctx.db).removeUser(albumId, userId: userId);
      await SyncStreamRepository(ctx.db).deleteAlbumsV1([SyncAlbumDeleteV1(albumId: albumId)]);
    }

    Future<List<int>> bucketCounts() async {
      final buckets = await sut.place(userId, city, .day).bucketSource().first;
      return buckets.map((bucket) => bucket.assetCount).toList();
    }

    Future<List<String>> assetIds() async {
      final assets = await sut.place(userId, city, .day).assetSource(0, 10);
      return assets.map((asset) => (asset as RemoteAsset).id).toList();
    }

    test('includes own assets', () async {
      final assetId = await newPlaceAsset(ownerId: userId);

      expect(await bucketCounts(), [1]);
      expect(await assetIds(), [assetId]);
    });

    test('includes partner assets even when the partner is not shown in the timeline', () async {
      await ctx.newPartner(sharedById: otherUserId, sharedWithId: userId, inTimeline: false);
      final assetId = await newPlaceAsset(ownerId: otherUserId);

      expect(await bucketCounts(), [1]);
      expect(await assetIds(), [assetId]);
    });

    test('excludes assets of a former partner', () async {
      await ctx.newPartner(sharedById: otherUserId, sharedWithId: userId);
      await newPlaceAsset(ownerId: otherUserId);
      await PartnerRepository(ctx.db).deletePartner(sharedById: otherUserId, sharedWithId: userId);

      expect(await bucketCounts(), isEmpty);
      expect(await assetIds(), isEmpty);
    });

    test('excludes assets of a user the current user only shares to', () async {
      await ctx.newPartner(sharedById: userId, sharedWithId: otherUserId);
      await newPlaceAsset(ownerId: otherUserId);

      expect(await bucketCounts(), isEmpty);
      expect(await assetIds(), isEmpty);
    });

    test('includes assets in a shared album once', () async {
      final assetId = await newPlaceAsset(ownerId: otherUserId);
      for (var i = 0; i < 2; i++) {
        await newSharedAlbum(ownerId: otherUserId, assetId: assetId);
      }

      expect(await bucketCounts(), [1]);
      expect(await assetIds(), [assetId]);
    });

    test('excludes assets of an album the user left', () async {
      final assetId = await newPlaceAsset(ownerId: otherUserId);
      final albumId = await newSharedAlbum(ownerId: otherUserId, assetId: assetId);
      await leaveAlbum(albumId);

      expect(await bucketCounts(), isEmpty);
      expect(await assetIds(), isEmpty);
    });

    test('emits new buckets when a partner or album is removed', () async {
      await ctx.newPartner(sharedById: otherUserId, sharedWithId: userId);
      await newPlaceAsset(ownerId: otherUserId);
      final albumOwner = await ctx.newUser();
      final albumAssetId = await newPlaceAsset(ownerId: albumOwner.id);
      final albumId = await newSharedAlbum(ownerId: albumOwner.id, assetId: albumAssetId);

      final queue = StreamQueue(
        sut
            .place(userId, city, .day)
            .bucketSource()
            .map((buckets) => buckets.fold(0, (total, bucket) => total + bucket.assetCount)),
      );
      expect(await queue.next, 2);

      await PartnerRepository(ctx.db).deletePartner(sharedById: otherUserId, sharedWithId: userId);
      expect(await queue.next, 1);

      await leaveAlbum(albumId);
      expect(await queue.next, 0);

      await queue.cancel();
    });
  });

  test('one day of All Photos, with or without its screenshots', () async {
    final user = await ctx.newUser();
    final day = DateTime(2026, 5, 4, 23, 30);
    await ctx.newRemoteAsset(ownerId: user.id, name: 'Screenshot_1.png', createdAt: day);
    final photo = await ctx.newRemoteAsset(ownerId: user.id, createdAt: day.subtract(const Duration(hours: 2)));
    await ctx.newRemoteAsset(ownerId: user.id, createdAt: day.add(const Duration(hours: 1)));
    final here = await ctx.newLocalAsset(checksum: 'here', createdAt: day.subtract(const Duration(hours: 5)));

    final all = sut.day([user.id], day);
    expect((await all.bucketSource().first).single.assetCount, 3);
    final photos = await sut.day([user.id], day, showScreenshots: false).assetSource(0, 9);
    expect(photos.map((asset) => asset.remoteId ?? asset.localId), [photo.id, here.id]);
  });

  group('live photos', () {
    test('remote-only live photo contains livePhotoVideoId and is marked as a motion photo', () async {
      final user = await ctx.newUser();
      final asset = await ctx.newRemoteAsset(ownerId: user.id, livePhotoVideoId: 'motion-photo-1');

      final assets = await sut.main([user.id], .day).assetSource(0, 10);

      expect(assets, hasLength(1));
      final remote = assets.single as RemoteAsset;
      expect(remote.id, asset.id);
      expect(remote.livePhotoVideoId, 'motion-photo-1');
      expect(remote.isMotionPhoto, isTrue);
      expect(remote.localId, isNull);
    });

    test('merged live photo resolves localId and is marked as a motion photo', () async {
      final user = await ctx.newUser();
      const checksum = 'shared-live-photo-checksum';
      final asset = await ctx.newRemoteAsset(ownerId: user.id, checksum: checksum, livePhotoVideoId: 'motion-photo-2');
      final local = await ctx.newLocalAsset(checksum: checksum);

      final assets = await sut.main([user.id], .day).assetSource(0, 10);

      expect(assets, hasLength(1));
      final remote = assets.single as RemoteAsset;
      expect(remote.id, asset.id);
      expect(remote.livePhotoVideoId, 'motion-photo-2');
      expect(remote.isMotionPhoto, isTrue);
      expect(remote.localId, local.id);
    });
  });

  group('localAlbum assets', () {
    late String userId;
    late String otherUserId;

    setUp(() async {
      final user = await ctx.newUser();
      userId = user.id;
      await ctx.newAuthUser(id: userId);
      final other = await ctx.newUser();
      otherUserId = other.id;
    });

    test('does not duplicate assets when a partner shares the checksum', () async {
      const checksum = 'shared-partner-checksum';
      final album = await ctx.newLocalAlbum();
      final local = await ctx.newLocalAsset(checksum: checksum);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: local.id);
      final myRemote = await ctx.newRemoteAsset(ownerId: userId, checksum: checksum);
      await ctx.newRemoteAsset(ownerId: otherUserId, checksum: checksum);

      final assets = await sut.localAlbum(album.id, .day).assetSource(0, 10);

      expect(assets, hasLength(1));
      final asset = assets.single as LocalAsset;
      expect(asset.id, local.id);
      // Must resolve the current user's remote id
      expect(asset.remoteId, myRemote.id);
    });

    test('leaves out what is in the locked folder, also in the count and on the cover', () async {
      final album = await ctx.newLocalAlbum();
      final hidden = await ctx.newRemoteAsset(ownerId: userId, visibility: .locked);
      final open = await ctx.newRemoteAsset(ownerId: userId);
      final files = [
        await ctx.newLocalAsset(checksum: hidden.checksum, createdAt: DateTime(2026, 5, 3)),
        await ctx.newLocalAsset(checksum: open.checksum, createdAt: DateTime(2026, 5, 2)),
        await ctx.newLocalAsset(createdAt: DateTime(2026, 5)),
        await ctx.newLocalAsset(size: 5, checksumOption: const .none(), createdAt: DateTime(2026, 4)),
      ];
      for (final file in files) {
        await ctx.newLocalAlbumAsset(albumId: album.id, assetId: file.id);
      }
      final empty = await ctx.newLocalAlbum();

      final assets = await sut.localAlbum(album.id, .day).assetSource(0, 10);
      expect(assets.map((asset) => asset.localId), [for (final file in files.skip(1)) file.id]);
      for (final groupBy in [GroupAssetsBy.day, GroupAssetsBy.none]) {
        final buckets = await sut.localAlbum(album.id, groupBy).bucketSource().first;
        expect(buckets.fold(0, (sum, bucket) => sum + bucket.assetCount), 3);
      }
      final albums = LocalAlbumRepository(ctx.db);
      expect({for (final album in await albums.getAll()) album.id: album.assetCount}, {album.id: 3, empty.id: 0});
      expect((await albums.getThumbnail(album.id))?.id, files[1].id);
    });

    test('what is hidden before Drime has it is only in the locked folder, once', () async {
      final album = await ctx.newLocalAlbum();
      for (final (checksum, day) in [('hidden', 3), ('hidden', 2), ('open', 1)]) {
        final file = await ctx.newLocalAsset(checksum: checksum, createdAt: DateTime(2026, 5, day));
        await ctx.newLocalAlbumAsset(albumId: album.id, assetId: file.id);
      }
      final inDrime = await ctx.newRemoteAsset(ownerId: userId, visibility: .locked);
      await ctx.db.localAssetRepository.hideHere(['hidden']);

      Future<int> count(TimelineQuery query) async =>
          (await query.bucketSource().first).fold<int>(0, (sum, bucket) => sum + bucket.assetCount);
      for (final query in [
        sut.main([userId], .day),
        sut.localAlbum(album.id, .day),
      ]) {
        expect((await query.assetSource(0, 10)).map((asset) => asset.checksum), ['open']);
        expect(await count(query), 1);
      }
      final locked = await sut.locked(userId, .day).assetSource(0, 10);
      expect(locked.map((asset) => asset.checksum), unorderedEquals(['hidden', inDrime.checksum]));
      expect(locked.whereType<RemoteAsset>().single.isLocked, true);
      for (final groupBy in [GroupAssetsBy.day, GroupAssetsBy.none]) {
        expect(await count(sut.locked(userId, groupBy)), 2);
      }
    });

    test('bucket count ignores a partner sharing the checksum', () async {
      const checksum = 'shared-partner-checksum';
      final album = await ctx.newLocalAlbum();
      final local = await ctx.newLocalAsset(checksum: checksum);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: local.id);
      await ctx.newRemoteAsset(ownerId: userId, checksum: checksum);
      await ctx.newRemoteAsset(ownerId: otherUserId, checksum: checksum);

      final buckets = await sut.localAlbum(album.id, .day).bucketSource().first;

      expect(buckets, hasLength(1));
      expect(buckets.single.assetCount, 1);
    });
  });

  group('main and the backup', () {
    test('shows the photos of every phone folder, whatever the backup is set to', () async {
      final user = await ctx.newUser();
      final photos = <String>[];
      for (final selection in BackupSelection.values) {
        final album = await ctx.newLocalAlbum(backupSelection: selection);
        final asset = await ctx.newLocalAsset();
        await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);
        photos.add(asset.id);
      }
      final query = sut.main([user.id], .day);

      final buckets = await query.bucketSource().first;
      expect(buckets.fold<int>(0, (sum, bucket) => sum + bucket.assetCount), photos.length);
      final assets = await query.assetSource(0, 10);
      expect(assets.map((asset) => (asset as LocalAsset).id), unorderedEquals(photos));
      // (not in Drime)
      expect(assets.every((asset) => asset.storage == AssetState.local), isTrue);
    });

    test('mainWithAllLocalAssets includes local assets regardless of album selection', () async {
      final user = await ctx.newUser();
      final none = await ctx.newLocalAlbum(backupSelection: .none);
      final excluded = await ctx.newLocalAlbum(backupSelection: .excluded);
      final unselectedAsset = await ctx.newLocalAsset();
      final excludedAsset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: none.id, assetId: unselectedAsset.id);
      await ctx.newLocalAlbumAsset(albumId: excluded.id, assetId: excludedAsset.id);

      final query = sut.mainWithAllLocalAssets([user.id], .day);

      final buckets = await query.bucketSource().first;
      expect(buckets.fold<int>(0, (sum, bucket) => sum + bucket.assetCount), 2);

      final assets = await query.assetSource(0, 10);
      expect(assets.map((asset) => (asset as LocalAsset).id), containsAll([unselectedAsset.id, excludedAsset.id]));
    });
  });
}
