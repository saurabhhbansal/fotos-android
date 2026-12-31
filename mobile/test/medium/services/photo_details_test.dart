import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/local/hidden_here.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/phone_details.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_exif.repository.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/utils/option.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:maplibre_gl/maplibre_gl.dart' show LatLng, LatLngBounds;
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';
import '../../repository.mocks.dart';
import '../repository_context.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MediumRepositoryContext ctx;
  late MockStorageRepository storage;
  late MockAssetApiRepository api;
  late RemoteAssetRepository remotes;
  late AssetService sut;

  setUpAll(() => initializeDateFormatting('en'));

  setUp(() {
    ctx = MediumRepositoryContext();
    storage = MockStorageRepository();
    api = MockAssetApiRepository();
    remotes = RemoteAssetRepository(ctx.db);
    when(() => storage.getFileForAsset(any())).thenAnswer((_) async => File('test/drime/fixtures/photo.jpg'));
    when(() => api.updateDescription(any(), any())).thenAnswer((_) async {});
    sut = AssetService(
      remoteRepository: remotes,
      exifRepository: RemoteExifRepository(ctx.db),
      localRepository: LocalAssetRepository(ctx.db),
      apiRepository: api,
      mediaRepository: MockAssetMediaRepository(),
      trashedLocalRepository: MockTrashedLocalAssetRepository(),
      phoneDetails: PhoneDetails(storage),
    );
  });

  tearDown(() => ctx.dispose());

  Future<LocalAsset> onPhone({String? checksum}) async {
    final row = await ctx.newLocalAsset(checksum: checksum);
    return (await LocalAssetRepository(ctx.db).get(row.id))!;
  }

  Future<ExifInfo?> detailsOf(BaseAsset asset) => sut.watchExif(asset).first;

  test('camera, size and place of a photo that is not backed up come from its file', () async {
    final details = (await detailsOf(await onPhone()))!;
    expect((details.make, details.model, details.lens), ('Samsung', 'Galaxy S25', 'Main lens'));
    expect((details.iso, details.exposureTime, details.fNumber), (50, '1/125 s', '1.8'));
    expect(details.fileSize, File('test/drime/fixtures/photo.jpg').lengthSync());
    expect(details.latitude, closeTo(30.7046, 0.0001));
    expect((details.city, details.country), ('Mohali', 'India'));
  });

  test(
    'photos that are only on this phone are on the map, in places and in their kinds; a place chosen for one wins',
    () async {
      final user = await ctx.newUser();
      final folder = await ctx.newLocalAlbum(name: 'Camera');
      Future<LocalAsset> photo(String checksum) async {
        final photo = await onPhone(checksum: checksum);
        await ctx.newLocalAlbumAsset(albumId: folder.id, assetId: photo.id);
        return photo;
      }

      final (first, _) = (await photo('one'), await photo('two'));
      // the same photo again, one that Drime has, and a hidden one
      await photo('two');
      await photo('there');
      await ctx.newRemoteAsset(ownerId: user.id, checksum: 'there');
      await photo('secret');
      await ctx.db.into(ctx.db.hiddenHereEntity).insert(HiddenHereEntityCompanion.insert(checksum: 'secret'));
      await sut.updateHere([first], location: const LatLng(48.2082, 16.3738));
      await sut.readPhone();

      expect(await sut.getPlaces(user.id), [('Mohali', 'phone:two'), ('Vienna', 'phone:one')]);
      final world = LatLngBounds(southwest: const LatLng(-80, -179), northeast: const LatLng(80, 179));
      final europe = LatLngBounds(southwest: const LatLng(40, 0), northeast: const LatLng(60, 30));
      final markers = await ctx.db.mapRepository
          .photos([user.id], TimelineMapOptions(bounds: world))
          .markerSource(world);
      expect(
        markers.map((marker) => (marker.assetId, marker.count)),
        unorderedEquals([('phone:one', 1), ('phone:two', 1)]),
      );

      final timelines = ctx.db.timelineRepository;
      Future<List<String?>> shown(TimelineQuery query) async => [
        for (final photo in await query.assetSource(0, 10)) photo.checksum,
      ];
      final onMap = timelines.geographicMap(
        [user.id],
        () => TimelineMapOptions(bounds: europe),
        const Stream.empty(),
        .day,
      );
      expect((await onMap.bucketSource().first).map((bucket) => bucket.assetCount), [1]);
      expect(await shown(onMap), ['one']);
      expect(await shown(timelines.place(user.id, 'Mohali', .day)), ['two']);

      final kinds = kindsOnPhone(await timelines.getOnlyOnPhone(user.id));
      expect(kinds[PhotoKind.capturedByMe]?.map((photo) => photo.checksum), contains('one'));
      verify(() => storage.getFileForAsset(any())).called(2);
      await sut.readPhone();
      verifyNever(() => storage.getFileForAsset(any()));
    },
  );

  test('the file also fills in what Drime does not know yet', () async {
    final user = await ctx.newUser();
    final remote = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'same');
    await ctx.newRemoteExif(assetId: remote.id, fileSize: 77);
    await onPhone(checksum: 'same');
    final details = (await detailsOf((await remotes.get(remote.id))!))!;
    expect((details.fileSize, details.model), (77, 'Galaxy S25'));
  });

  test('a caption of a photo that is not backed up shows at once and goes along with the backup', () async {
    final photo = await onPhone(checksum: 'sum');
    await sut.saveCaption(photo, 'At the lake');
    expect((await detailsOf(photo))!.description, 'At the lake');
    expect(await RemoteAlbumRepository(ctx.db).hasWishes(), isTrue);

    final user = await ctx.newUser();
    await sut.sendWaiting(user.id);
    verifyNever(() => api.updateDescription(any(), any()));

    final remote = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'sum');
    await ctx.newRemoteExif(assetId: remote.id);
    await sut.sendWaiting(user.id);
    verify(() => api.updateDescription(remote.id, 'At the lake')).called(1);
    expect(await RemoteAlbumRepository(ctx.db).hasWishes(), isFalse);
    expect((await detailsOf((await remotes.get(remote.id))!))!.description, 'At the lake');
  });

  test('a caption that can not be saved now is kept and tried again', () async {
    final user = await ctx.newUser();
    final remote = await ctx.newRemoteAsset(ownerId: user.id);
    await ctx.newRemoteExif(assetId: remote.id);
    final photo = (await remotes.get(remote.id))!;
    when(() => api.updateDescription(any(), any())).thenThrow(const SocketException('offline'));
    await sut.saveCaption(photo, 'Kept');
    expect((await detailsOf(photo))!.description, 'Kept');

    when(() => api.updateDescription(any(), any())).thenAnswer((_) async {});
    await sut.sendWaiting(user.id);
    verify(() => api.updateDescription(remote.id, 'Kept')).called(2);
    expect(await RemoteAlbumRepository(ctx.db).hasWishes(), isFalse);
  });

  test('a new date and place of a photo that is not backed up show at once, and go along with the backup', () async {
    final photo = await onPhone(checksum: 'sum');
    await sut.updateHere([photo], dateTime: '2020-05-04T10:00:00.000+02:00');
    await sut.updateHere([photo], location: const LatLng(1, 2));
    Future<LocalAsset> now() async => (await LocalAssetRepository(ctx.db).get(photo.id))!;
    expect((await now()).createdAt.isAtSameMomentAs(DateTime.utc(2020, 5, 4, 8)), isTrue);
    expect(((await detailsOf(photo))!.latitude, (await detailsOf(photo))!.longitude), (1, 2));

    // the gallery is read again, and says what the file says
    final album = await ctx.newLocalAlbum(backupSelection: .selected);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await LocalAlbumRepository(ctx.db).processDelta(
        updates: [photo.copyWith(name: 'read again.jpg')],
        deletes: const [],
        assetAlbums: {
          photo.id: [album.id],
        },
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    expect((await now()).name, 'read again.jpg');
    expect((await now()).createdAt.isAtSameMomentAs(DateTime.utc(2020, 5, 4, 8)), isTrue);

    final user = await ctx.newUser();
    await sut.sendWaiting(user.id);
    verifyZeroInteractions(api);
    final remote = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'sum');
    await ctx.newRemoteExif(assetId: remote.id);
    Future<void> send() => api.update(
      [remote.id],
      location: const Option.some(LatLng(1, 2)),
      dateTimeOriginal: const Option.some('2020-05-04T10:00:00.000+02:00'),
    );
    when(send).thenThrow(const SocketException('offline'));
    await sut.sendWaiting(user.id);
    expect(await RemoteAlbumRepository(ctx.db).hasWishes(), isTrue);
    when(send).thenAnswer((_) async {});
    await sut.sendWaiting(user.id);
    verify(send).called(2);
    expect(await RemoteAlbumRepository(ctx.db).hasWishes(), isFalse);
    expect((await remotes.get(remote.id))!.createdAt.isAtSameMomentAs(DateTime.utc(2020, 5, 4, 8)), isTrue);
  });

  test('several photos that are not backed up keep their distance', () async {
    final photo = await onPhone();
    await sut.moveDatesHere([photo], -60);
    final now = (await LocalAssetRepository(ctx.db).get(photo.id))!;
    expect(photo.createdAt.difference(now.createdAt), const Duration(hours: 1));
  });
}
