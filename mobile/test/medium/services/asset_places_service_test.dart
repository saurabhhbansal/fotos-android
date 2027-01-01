import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset_places.model.dart';
import 'package:immich_mobile/domain/services/asset_places.service.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';
import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late FreedAssetRepository freed;
  late MockStorageRepository storage;
  late AssetPlacesService sut;
  late Directory directory;

  setUp(() async {
    ctx = MediumRepositoryContext();
    freed = FreedAssetRepository(ctx.db);
    storage = MockStorageRepository();
    sut = AssetPlacesService(ctx.db.remoteAssetRepository, freed, storage);
    directory = await Directory.systemTemp.createTemp('places');
    await ctx.newAuthUser(id: 'me');
    await ctx.newUser(id: 'me');
    final file = await File('${directory.path}/photo.jpg').writeAsBytes([1, 2, 3]);
    when(() => storage.getFileForAsset(any())).thenAnswer((_) async => file);
  });

  tearDown(() async {
    await ctx.dispose();
    await directory.delete(recursive: true);
  });

  Future<AssetPlaces?> placesOf(String remoteId) async =>
      sut.of((await ctx.db.remoteAssetRepository.get(remoteId))!, userId: 'me');

  test('a photo that left the phone is a small copy here and safe in Drime', () async {
    await ctx.newRemoteAsset(id: 'remote', ownerId: 'me', checksum: 'sum');
    await ctx.newLocalAsset(id: '1', checksum: 'sum');
    await freed.add(await freed.describe({'1': 'remote'}));
    await freed.setCopy('1', (id: '10', size: 700));
    await ctx.db.localAssetRepository.deleteAssets(['1']);

    expect(await placesOf('remote'), const AssetPlaces(phone: OnPhone.smallCopy, phoneBytes: 700, drime: InDrime.safe));
  });

  test('one that was never here is only in Drime', () async {
    await ctx.newRemoteAsset(id: 'remote', ownerId: 'me', checksum: 'sum');

    expect(await placesOf('remote'), const AssetPlaces(phone: OnPhone.nothing, drime: InDrime.safe));
  });

  test('one in the trash of Drime is not called safe', () async {
    await ctx.newRemoteAsset(id: 'remote', ownerId: 'me', checksum: 'sum', deletedAt: DateTime(2026));
    await ctx.newLocalAsset(id: '1', checksum: 'sum');

    expect(await placesOf('remote'), const AssetPlaces(phone: OnPhone.original, phoneBytes: 3, drime: InDrime.inTrash));
  });

  test('one that is only on the phone is not backed up', () async {
    await ctx.newLocalAsset(id: '1', checksum: 'sum');
    final local = (await ctx.db.localAssetRepository.get('1'))!;

    expect(
      await sut.of(local, userId: 'me'),
      const AssetPlaces(phone: OnPhone.original, phoneBytes: 3, drime: InDrime.missing),
    );
  });

  test('says nothing about the photos of somebody else', () async {
    await ctx.newUser(id: 'them');
    await ctx.newRemoteAsset(id: 'theirs', ownerId: 'them', checksum: 'sum');

    expect(await placesOf('theirs'), isNull);
  });
}
