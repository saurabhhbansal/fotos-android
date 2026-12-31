import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/remote/album.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/widget_picture.repository.dart';
import 'package:immich_mobile/services/widget_feeder.dart';

import '../repository_context.dart';

/// What the widgets on the Home Screen may show
void main() {
  late MediumRepositoryContext ctx;
  late Directory directory;
  late WidgetFeeder sut;
  late String userId;
  late Set<String> offline;
  late Set<String> unfit;
  final now = DateTime(2026, 12, 30, 9);

  setUp(() async {
    ctx = MediumRepositoryContext();
    directory = await Directory.systemTemp.createTemp('widget');
    offline = {};
    unfit = {};
    sut = WidgetFeeder(
      directory: Directory('${directory.path}/widget'),
      pictures: WidgetPictureRepository(ctx.db),
      download: (id, file) async {
        if (offline.contains(id)) {
          await file.writeAsString('half');
          throw const SocketException('offline');
        }
        await file.writeAsString(id);
      },
      fit: (ids) async => ids.toSet().difference(unfit),
    );
    userId = (await ctx.newUser()).id;
    await ctx.newAuthUser(id: userId);
  });

  tearDown(() async {
    await ctx.dispose();
    await directory.delete(recursive: true);
  });

  Future<String> photo({
    AssetVisibility? visibility,
    bool? isFavorite,
    AssetType? type,
    DateTime? deletedAt,
    String? checksum,
    String taken = '2026-05-05',
  }) async {
    final asset = await ctx.newRemoteAsset(
      ownerId: userId,
      visibility: visibility ?? .timeline,
      isFavorite: isFavorite,
      type: type ?? .image,
      deletedAt: deletedAt,
      checksum: checksum,
    );
    await (ctx.db.update(ctx.db.remoteAssetEntity)..where((row) => row.id.equals(asset.id))).write(
      RemoteAssetEntityCompanion(groupDate: .new(taken), localDateTime: .new(DateTime.parse('${taken}T12:00:00Z'))),
    );
    return asset.id;
  }

  Future<void> hide(String id) => (ctx.db.update(
    ctx.db.remoteAssetEntity,
  )..where((row) => row.id.equals(id))).write(const RemoteAssetEntityCompanion(visibility: .new(.locked)));

  Future<List<Object?>> set(String name) async => ((await sut.read())!['sets'] as Map)[name] as List;
  Set<String> files() => {
    for (final file in sut.directory.listSync())
      if (file.path.endsWith('.jpg')) file.uri.pathSegments.last.substring(0, 36),
  };

  test('never a hidden or deleted photo, nor a video', () async {
    final shown = await photo();
    final favorite = await photo(isFavorite: true);
    await photo(visibility: .locked, isFavorite: true);
    await photo(visibility: .hidden);
    await photo(deletedAt: DateTime(2026));
    await photo(type: .video);
    await sut.fill({}, time: now);
    expect(await set(WidgetFeeder.all), unorderedEquals([shown, favorite]));
    expect(await set(WidgetFeeder.favorites), [favorite]);
    expect(files(), {shown, favorite});
  });

  test('a new widget shows favorites, and with few of them others that are fit to be seen', () async {
    final favorite = await photo(isFavorite: true);
    final passport = await photo(taken: '2024-12-30');
    final album = await ctx.newRemoteAlbum(ownerId: userId, name: 'Papers');
    await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: passport);
    final other = await photo();
    unfit = {passport};
    await sut.fill({album.id}, time: now);
    expect(await set(WidgetFeeder.start), [favorite, other]);
    expect(await set(WidgetFeeder.all), unorderedEquals([favorite, other]));
    expect(((await sut.read())!['memories'] as Map)['2026-12-30'], isEmpty);
    expect(await set(album.id), [passport], reason: 'chosen on purpose');
    for (var i = 0; i < 5; i++) {
      await photo(isFavorite: true);
    }
    await sut.fill({}, time: now);
    expect(await set(WidgetFeeder.start), allOf(hasLength(6), isNot(contains(other))));
  });

  test('an album that was chosen, also if it is excluded from All Photos', () async {
    final asset = await photo();
    final other = await photo();
    final album = await ctx.newRemoteAlbum(ownerId: userId, name: 'Trip');
    await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: asset);
    await (ctx.db.update(ctx.db.remoteAlbumEntity)..where((row) => row.id.equals(album.id))).write(
      const RemoteAlbumEntityCompanion(isExcludedFromTimeline: .new(true)),
    );
    await sut.fill({album.id}, time: now);
    expect(await set(WidgetFeeder.all), [other]);
    expect(await set(album.id), [asset]);
    expect((await sut.read())!['albums'], [
      {'id': album.id, 'name': 'Trip'},
    ]);
    expect(await sut.check(), isFalse);
  });

  test('what is hidden later goes at once, from the folder as well', () async {
    final stays = await photo(isFavorite: true);
    final goes = await photo(isFavorite: true, taken: '2020-12-30');
    await sut.fill({}, time: now);
    expect(files(), {stays, goes});
    expect(await sut.check(), isFalse);
    await hide(goes);
    expect(await sut.check(), isTrue);
    expect(jsonEncode(await sut.read()), isNot(contains(goes)));
    expect(files(), {stays});
  });

  test('memories of today and the days after, over the end of the year', () async {
    final today = await photo(taken: '2024-12-30');
    final newYear = await photo(taken: '2023-01-01');
    await photo(taken: '2026-12-30');
    await photo(taken: '2024-12-29');
    await sut.fill({}, time: now);
    expect((await sut.read())!['memories'], {
      '2026-12-30': [
        {'id': today, 'year': 2024},
      ],
      '2026-12-31': isEmpty,
      '2027-01-01': [
        {'id': newYear, 'year': 2023},
      ],
      '2027-01-02': isEmpty,
    });
  });

  test('not again before its time, unless an album was chosen since', () async {
    final album = await ctx.newRemoteAlbum(ownerId: userId, name: 'Trip');
    const age = Duration(minutes: 30);
    expect(await sut.fill({}, age: age, time: now), isTrue);
    expect(await sut.fill({}, age: age, time: now.add(const Duration(minutes: 29))), isFalse);
    expect(await sut.fill({album.id}, age: age, time: now.add(const Duration(minutes: 29))), isTrue);
    expect(await sut.fill({album.id}, age: age, time: now.add(const Duration(hours: 1))), isTrue);
  });

  test('without a connection, only what is on the phone', () async {
    await ctx.newLocalAsset(id: '42', checksum: 'same');
    final both = await photo(checksum: 'same');
    final onlyDrime = await photo();
    offline = {both, onlyDrime};
    await sut.fill({}, time: now);
    expect(await set(WidgetFeeder.all), [both]);
    expect(((await sut.read())!['pictures'] as Map)[both], containsPair('local', '42'));
    expect(files(), isEmpty, reason: 'no half pictures either');
    await sut.clear();
    expect(await sut.read(), isNull);
  });
}
