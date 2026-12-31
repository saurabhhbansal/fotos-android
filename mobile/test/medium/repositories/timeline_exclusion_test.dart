import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/memory.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/timeline.repository.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../repository_context.dart';

/// "Exclude from All Photos" on an album
void main() {
  late MediumRepositoryContext ctx;
  late TimelineRepository sut;
  late RemoteAlbumRepository remoteAlbums;
  late LocalAlbumRepository localAlbums;
  late LocalAssetRepository localAssets;
  late String userId;

  setUpAll(() async {
    await initializeDateFormatting();
  });

  setUp(() async {
    ctx = MediumRepositoryContext();
    sut = TimelineRepository(ctx.db);
    remoteAlbums = RemoteAlbumRepository(ctx.db);
    localAlbums = LocalAlbumRepository(ctx.db);
    localAssets = LocalAssetRepository(ctx.db);
    userId = (await ctx.newUser()).id;
    await ctx.newAuthUser(id: userId);
  });

  tearDown(() async {
    await ctx.dispose();
  });

  /// The ids a timeline shows. The headers must count exactly the photos below them.
  Future<Set<String>> shown(TimelineQuery query) async {
    final assets = await query.assetSource(0, 100);
    final buckets = await query.bucketSource().first;
    expect(buckets.fold(0, (sum, bucket) => sum + bucket.assetCount), assets.length);
    final ids = assets.map((asset) => asset.remoteId ?? asset.localId!).toSet();
    expect(ids, hasLength(assets.length));
    return ids;
  }

  Future<Set<String>> allPhotos() => shown(sut.main([userId], .day));

  Future<String> newPhoneAlbum() async => (await ctx.newLocalAlbum(backupSelection: .selected)).id;

  Future<String> newPhonePhoto(String albumId, {String? checksum}) async {
    final asset = await ctx.newLocalAsset(checksum: checksum);
    await ctx.newLocalAlbumAsset(albumId: albumId, assetId: asset.id);
    return asset.id;
  }

  Future<String> newCloudPhoto({String? checksum, String? albumId}) async {
    final asset = await ctx.newRemoteAsset(ownerId: userId, checksum: checksum);
    if (albumId != null) {
      await ctx.newRemoteAlbumAsset(albumId: albumId, assetId: asset.id);
    }
    return asset.id;
  }

  test('photos that Drime does not have yet: of all folders, and only when their content was read', () async {
    final camera = (await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected)).id;
    final chat = (await ctx.newLocalAlbum(name: 'Chat', backupSelection: .none)).id;
    final here = await newPhonePhoto(camera, checksum: 'here');
    await newPhonePhoto(camera, checksum: 'in Drime');
    await newCloudPhoto(checksum: 'in Drime');
    await newPhonePhoto(camera, checksum: 'hidden');
    await ctx.newRemoteAsset(ownerId: userId, checksum: 'hidden', visibility: .locked);
    final inChat = await newPhonePhoto(chat, checksum: 'chat');
    final unread = await ctx.newLocalAsset(checksumOption: const .none());
    await ctx.newLocalAlbumAsset(albumId: camera, assetId: unread.id);

    final found = await sut.getOnlyOnPhone(userId);
    expect(found.map((photo) => (photo.asset.id, photo.folder)), unorderedEquals([(here, 'Camera'), (inChat, 'Chat')]));
  });

  group('album', () {
    late String excluded;
    late String other;
    late String inExcluded;
    late String inBoth;
    late String inOther;
    late String inNone;

    setUp(() async {
      excluded = (await ctx.newRemoteAlbum(ownerId: userId)).id;
      other = (await ctx.newRemoteAlbum(ownerId: userId)).id;
      inExcluded = await newCloudPhoto(albumId: excluded);
      inBoth = await newCloudPhoto(albumId: excluded);
      await ctx.newRemoteAlbumAsset(albumId: other, assetId: inBoth);
      inOther = await newCloudPhoto(albumId: other);
      inNone = await newCloudPhoto();
    });

    test('is not excluded by default', () async {
      expect((await remoteAlbums.get(excluded))!.isExcludedFromTimeline, isFalse);
      expect(await allPhotos(), {inExcluded, inBoth, inOther, inNone});
    });

    test('leaves its photos out, also those in a normal album, and brings them back', () async {
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      expect((await remoteAlbums.get(excluded))!.isExcludedFromTimeline, isTrue);
      expect(await allPhotos(), {inOther, inNone});
      expect(await shown(sut.main([userId], .month)), {inOther, inNone});

      await remoteAlbums.setExcludedFromTimeline(excluded, false);
      expect(await allPhotos(), {inExcluded, inBoth, inOther, inNone});
    });

    test('keeps its photos in albums, other pages and the picker', () async {
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      expect(await shown(sut.remoteAlbum(excluded, .day)), {inExcluded, inBoth});
      expect(await shown(sut.remoteAlbum(other, .day)), {inBoth, inOther});
      expect(await shown(sut.remote(userId, .day)), {inExcluded, inBoth, inOther, inNone});
      expect(await shown(sut.mainWithAllLocalAssets([userId], .day)), {inExcluded, inBoth, inOther, inNone});
    });

    test('follows photos that are added, removed, and an album that is deleted', () async {
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      await remoteAlbums.addAssets(excluded, [inNone]);
      expect(await allPhotos(), {inOther});

      await remoteAlbums.removeAssets(excluded, [inBoth]);
      expect(await allPhotos(), {inOther, inBoth});

      await remoteAlbums.deleteAlbum(excluded);
      expect(await allPhotos(), {inExcluded, inBoth, inOther, inNone});
    });

    test('updates an open timeline', () async {
      final counts = sut
          .main([userId], .day)
          .bucketSource()
          .map((buckets) => buckets.fold(0, (sum, bucket) => sum + bucket.assetCount));
      final expectation = expectLater(counts, emitsInOrder([4, emitsThrough(2), emitsThrough(4)]));
      await pumpEventQueue();
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      await pumpEventQueue();
      await remoteAlbums.setExcludedFromTimeline(excluded, false);
      await expectation;
    });

    test('stays excluded when the album is renamed', () async {
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      final album = (await remoteAlbums.get(excluded))!;
      // What the server answers does not know about the exclusion
      await remoteAlbums.updateAlbum(album.copyWith(name: 'New name', isExcludedFromTimeline: false));

      final updated = (await remoteAlbums.get(excluded))!;
      expect(updated.name, 'New name');
      expect(updated.isExcludedFromTimeline, isTrue);
    });

    test('tells whether a photo is left out', () async {
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      final assets = await sut.mainWithAllLocalAssets([userId], .day).assetSource(0, 100);
      for (final asset in assets) {
        final isExcluded = await sut.watchIsExcluded(asset).first;
        expect(isExcluded, asset.remoteId == inExcluded || asset.remoteId == inBoth);
      }
    });

    test('leaves its photos out of memories', () async {
      final memories = MemoryRepository(ctx.db);
      final mixed = await ctx.newMemory(ownerId: userId);
      await ctx.newMemoryAsset(memoryId: mixed.id, assetId: inExcluded);
      await ctx.newMemoryAsset(memoryId: mixed.id, assetId: inNone);
      final onlyExcluded = await ctx.newMemory(ownerId: userId);
      await ctx.newMemoryAsset(memoryId: onlyExcluded.id, assetId: inBoth);
      expect(await memories.getAll(userId), hasLength(2));

      final changed = memories.watchChanges().first;
      await pumpEventQueue();
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      await changed.timeout(const Duration(seconds: 5));

      final result = await memories.getAll(userId);
      expect(result.single.id, mixed.id);
      expect(result.single.assets.single.id, inNone);
      expect((await memories.get(mixed.id))!.assets.single.id, inNone);
      expect(await memories.get(onlyExcluded.id), isNull);
    });
  });

  group('phone album', () {
    late String excluded;
    late String camera;

    setUp(() async {
      excluded = await newPhoneAlbum();
      camera = await newPhoneAlbum();
      await localAlbums.setExcludedFromTimeline(excluded, true);
    });

    test('leaves its photos out, backed up or not', () async {
      await newPhonePhoto(excluded);
      await newPhonePhoto(excluded, checksum: 'backed-up');
      await newCloudPhoto(checksum: 'backed-up');
      final inCamera = await newPhonePhoto(camera);
      expect(await allPhotos(), {inCamera});
      expect(await shown(sut.localAlbum(excluded, .day)), hasLength(2));
      expect(await shown(sut.localAlbum(excluded, .none)), hasLength(2));
      expect(await shown(sut.mainWithAllLocalAssets([userId], .day)), hasLength(3));

      await localAlbums.setExcludedFromTimeline(excluded, false);
      expect(await allPhotos(), hasLength(3));
    });

    test('leaves out a copy in another album', () async {
      await newPhonePhoto(excluded, checksum: 'same');
      await newPhonePhoto(camera, checksum: 'same');
      expect(await allPhotos(), isEmpty);
    });

    test('still leaves a photo out after it was freed from the phone, and lists it in the album', () async {
      final freed = await newPhonePhoto(excluded, checksum: 'freed');
      final freedCamera = await newPhonePhoto(camera, checksum: 'freed-camera');
      final cloud = await newCloudPhoto(checksum: 'freed');
      final cloudCamera = await newCloudPhoto(checksum: 'freed-camera');
      await localAssets.deleteAssets([freed, freedCamera]);

      expect(await allPhotos(), {cloudCamera});
      expect(await shown(sut.localAlbum(excluded, .day)), {cloud});
      expect(await shown(sut.localAlbum(excluded, .none)), {cloud});
      expect(await shown(sut.localAlbum(camera, .day)), {cloudCamera}, reason: 'its folder keeps showing it');

      await localAlbums.setExcludedFromTimeline(excluded, false);
      expect(await allPhotos(), {cloud, cloudCamera});
    });

    test('also covers photos that were freed before it was excluded', () async {
      final freed = await newPhonePhoto(camera, checksum: 'freed');
      await newCloudPhoto(checksum: 'freed');
      await localAssets.deleteAssets([freed]);
      expect(await allPhotos(), hasLength(1));

      await localAlbums.setExcludedFromTimeline(camera, true);
      expect(await allPhotos(), isEmpty);
    });

    test('is kept when Android drops the emptied album', () async {
      final album = await ctx.newLocalAlbum(backupSelection: .none);
      await localAlbums.setExcludedFromTimeline(album.id, true);
      final freed = await newPhonePhoto(album.id, checksum: 'freed');
      await newCloudPhoto(checksum: 'freed');
      await localAssets.deleteAssets([freed]);

      await localAlbums.updateAll([]);
      await localAlbums.deleteAlbum(album.id);

      expect((await localAlbums.getAll()).map((album) => album.id), contains(album.id));
      expect(await allPhotos(), isEmpty);
    });

    test('stays excluded when the phone is read again', () async {
      final album = LocalAlbum(id: excluded, name: 'Renamed', updatedAt: DateTime(2026), backupSelection: .selected);
      await localAlbums.updateAll([album]);
      await localAlbums.upsert(album);
      final stored = (await localAlbums.getAll()).singleWhere((album) => album.id == excluded);
      expect(stored.name, 'Renamed');
      expect(stored.isExcludedFromTimeline, isTrue);
    });

    test('brings a photo back that was moved to another album', () async {
      final before = await newPhonePhoto(excluded, checksum: 'moved');
      final cloud = await newCloudPhoto(checksum: 'moved');
      // Moving a file can give it a new id. Its checksum is only known a moment later.
      await localAssets.deleteAssets([before]);
      final after = await ctx.newLocalAsset(checksumOption: const .none());
      await ctx.newLocalAlbumAsset(albumId: camera, assetId: after.id);
      await localAssets.updateHashes({after.id: 'moved'});
      expect(await allPhotos(), {cloud});

      // Also when it is freed from its new album later
      await localAssets.deleteAssets([after.id]);
      expect(await allPhotos(), {cloud});
    });

    test('leaves out the earlier version of an edited photo', () async {
      final photo = await newPhonePhoto(excluded, checksum: 'original');
      await newCloudPhoto(checksum: 'original');
      await (ctx.db.localAssetEntity.update()..where((row) => row.id.equals(photo))).write(
        const LocalAssetEntityCompanion(checksum: Value(null)),
      );
      await localAssets.updateHashes({photo: 'edited'});
      expect(await allPhotos(), isEmpty);
    });

    test('does not remember the albums of files that were never hashed', () async {
      final photo = await ctx.newLocalAsset(checksumOption: const .none());
      await ctx.newLocalAlbumAsset(albumId: excluded, assetId: photo.id);
      await localAssets.deleteAssets([photo.id]);
      expect(await ctx.db.formerLocalAlbumAssetEntity.select().get(), isEmpty);
    });
  });
}
