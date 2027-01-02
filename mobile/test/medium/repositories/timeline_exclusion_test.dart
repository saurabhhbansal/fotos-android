import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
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

  test('the account page counts what All Photos shows, each once', () async {
    final camera = await newPhoneAlbum();
    await newPhonePhoto(camera, checksum: 'only here');
    await newPhonePhoto(camera, checksum: 'in both');
    await newCloudPhoto(checksum: 'in both');
    await newCloudPhoto();
    await ctx.newRemoteAsset(ownerId: userId, type: .video);
    await ctx.newRemoteAsset(ownerId: userId, visibility: .locked);

    expect(await sut.watchCounts([userId]).first, (photos: 3, videos: 1));
    expect(await allPhotos(), hasLength(4));
  });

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

    test('leaves its photos out of what the app picks', () async {
      final photos = RemoteAssetRepository(ctx.db);
      expect(await photos.getLeftOut(), isEmpty);
      final changed = photos.watchLibrary().first;
      await pumpEventQueue();
      await remoteAlbums.setExcludedFromTimeline(excluded, true);
      await changed.timeout(const Duration(seconds: 5));
      expect(await photos.getLeftOut(), {inExcluded, inBoth});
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

  group('the filters of All Photos', () {
    test('photos in Drime and on this phone, by what they are', () async {
      final folder = await newPhoneAlbum();
      Future<String> onPhone({String? name, String? checksum, bool? isFavorite, AssetType? type}) async {
        final asset = await ctx.newLocalAsset(name: name, checksum: checksum, isFavorite: isFavorite, type: type);
        await ctx.newLocalAlbumAsset(albumId: folder, assetId: asset.id);
        return asset.id;
      }

      final heart = (await ctx.newRemoteAsset(ownerId: userId, isFavorite: true)).id;
      final heartHere = await onPhone(isFavorite: true);
      final edited = (await ctx.newRemoteAsset(ownerId: userId, isEdited: true)).id;
      final live = (await ctx.newRemoteAsset(ownerId: userId, livePhotoVideoId: 'motion')).id;
      final video = (await ctx.newRemoteAsset(ownerId: userId, type: .video)).id;
      final videoHere = await onPhone(type: .video);
      final shot = (await ctx.newRemoteAsset(ownerId: userId, checksum: 'shot', name: 'IMG_1.PNG')).id;
      final shotHere = await onPhone(name: 'Screenshot_2026.png');
      final inAlbum = (await ctx.newRemoteAsset(ownerId: userId)).id;
      final album = await ctx.newRemoteAlbum(ownerId: userId);
      await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: inAlbum);
      await sut.setKind(.screenshots, [(await RemoteAssetRepository(ctx.db).get(shot))!]);

      final all = {heart, heartHere, edited, live, video, videoHere, shot, shotHere, inAlbum};
      Future<Set<String>> filtered(TimelineFilter filter, {bool showScreenshots = true}) =>
          shown(sut.main([userId], .day, filter: filter, showScreenshots: showScreenshots));
      expect(await filtered(.all), all);
      expect(await filtered(.favorites), {heart, heartHere});
      expect(await filtered(.edited), {edited});
      expect(await filtered(.livePhotos), {live});
      expect(await filtered(.videos), {video, videoHere});
      expect(await filtered(.photos), all.difference({video, videoHere}));
      expect(await filtered(.notInAlbum), all.difference({inAlbum}));
      expect(await filtered(.screenshots), {shot, shotHere});
      expect(await filtered(.portrait), isEmpty);
      expect(await filtered(.all, showScreenshots: false), all.difference({shot, shotHere}));
      expect(await filtered(.screenshots, showScreenshots: false), {shot, shotHere});
      expect(await shown(sut.favorite(userId, .day)), {heart, heartHere});
      expect(await shown(sut.video(userId, .day)), {video, videoHere});
    });

    test('a list of a kind takes the place of the last one, and open timelines follow', () async {
      final one = (await ctx.newRemoteAsset(ownerId: userId)).id;
      final two = (await ctx.newRemoteAsset(ownerId: userId)).id;
      Future<BaseAsset> get(String id) async => (await RemoteAssetRepository(ctx.db).get(id))!;
      final counts = <int>[];
      final watching = sut
          .main([userId], .day, filter: .portrait)
          .bucketSource()
          .listen((buckets) => counts.add(buckets.fold(0, (sum, bucket) => sum + bucket.assetCount)));
      await sut.setKind(.portrait, [await get(one)]);
      await sut.setKind(.portrait, [await get(two)]);
      expect(await shown(sut.main([userId], .day, filter: .portrait)), {two});
      await pumpEventQueue();
      expect(counts.last, 1);
      await watching.cancel();
    });
  });
}
