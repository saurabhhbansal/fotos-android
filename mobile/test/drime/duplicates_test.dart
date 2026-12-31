import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/phone_copies.dart';
import 'package:immich_mobile/drime/phone_files.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:mocktail/mocktail.dart';

import '../medium/repository_context.dart';
import '../service.mocks.dart';

class _Storage implements StorageRepository {
  final files = <String, File>{};

  /// Told when a file is asked for
  void Function(String id)? asked;

  @override
  Future<File?> getFileForAsset(String assetId) async {
    asked?.call(assetId);
    return files[assetId];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late MediumRepositoryContext ctx;
  late Directory directory;
  late _Storage storage;
  late MockAssetService assets;
  late MockNativeSyncApi nativeSync;
  late PhoneCopies copies;

  setUp(() async {
    ctx = MediumRepositoryContext();
    directory = await Directory.systemTemp.createTemp('copies');
    storage = _Storage();
    assets = MockAssetService();
    when(() => assets.deleteLocal(any())).thenAnswer((call) async => (call.positionalArguments.first as List).length);
    nativeSync = MockNativeSyncApi();
    final localAssets = LocalAssetRepository(ctx.db);
    copies = PhoneCopies(localAssets, storage, assets, PhoneFiles(localAssets, nativeSync), nativeSync);
  });

  tearDown(() async {
    await ctx.dispose();
    await directory.delete(recursive: true);
  });

  test('finds exact copies in several folders, the one of the camera first', () async {
    final camera = await ctx.newLocalAlbum(name: 'Camera');
    final chat = await ctx.newLocalAlbum(name: 'WhatsApp Images');
    await ctx.newLocalAsset(id: 'chat', checksum: 'same', createdAt: DateTime(2026, 1, 1), isFavorite: false);
    await ctx.newLocalAsset(id: 'camera', checksum: 'same', createdAt: DateTime(2026, 1, 2), isFavorite: false);
    await ctx.newLocalAsset(id: 'single', checksum: 'other');
    await ctx.newLocalAlbumAsset(albumId: camera.id, assetId: 'camera');
    await ctx.newLocalAlbumAsset(albumId: chat.id, assetId: 'chat');
    final groups = await copies.find();
    expect(groups.single.map((copy) => (copy.asset.id, copy.folders.single)), [
      ('camera', 'Camera'),
      ('chat', 'WhatsApp Images'),
    ]);
  });

  test('reads what the backup has not read, where another file is as large', () async {
    await ctx.newLocalAsset(id: 'camera', checksum: 'same', size: 100);
    await ctx.newLocalAsset(id: 'chat', checksumOption: const .none(), size: 100);
    await ctx.newLocalAsset(id: 'as large', checksumOption: const .none(), size: 100);
    await ctx.newLocalAsset(id: 'alone', checksumOption: const .none(), size: 101);
    when(() => nativeSync.hashAssets(any())).thenAnswer(
      (call) async => [
        for (final id in call.positionalArguments.first as List<String>)
          HashResult(assetId: id, hash: id == 'chat' ? 'same' : 'other'),
      ],
    );
    final groups = await copies.find();
    expect(groups.single.map((copy) => copy.asset.id), unorderedEquals(['camera', 'chat']));
    final read = verify(() => nativeSync.hashAssets(captureAny())).captured.single;
    expect(read, unorderedEquals(['chat', 'as large']));
  });

  test('says nothing about hidden photos', () async {
    final user = await ctx.newUser();
    await ctx.newRemoteAsset(ownerId: user.id, checksum: 'same', visibility: AssetVisibility.locked);
    await ctx.newLocalAsset(checksum: 'same');
    await ctx.newLocalAsset(checksum: 'same');
    expect(await copies.find(), isEmpty);
  });

  test('only what is the same to the last byte goes', () async {
    File file(String name, List<int> data) => File('${directory.path}/$name')..writeAsBytesSync(data);
    storage.files.addAll({
      'keep': file('keep', [1, 2, 3]),
      'same': file('same', [1, 2, 3]),
      'edited': file('edited', [1, 2, 4]),
    });
    final gone = await copies.merge([
      (keep: 'keep', remove: ['same', 'edited', 'missing', 'keep']),
      (keep: 'missing', remove: ['same']),
    ]);
    expect(gone, (gone: 1, changed: 0, unread: 1));
    verify(() => assets.deleteLocal(['same'])).called(1);
  });

  test('what changes while the others are read stays, and so does the copy of what changed', () async {
    for (final name in ['keep 1', 'copy 1', 'keep 2', 'copy 2', 'keep 3', 'copy 3']) {
      storage.files[name] = File('${directory.path}/$name')..writeAsBytesSync([1, 2, 3]);
    }
    storage.asked = (id) {
      if (id == 'keep 3') {
        storage.files['copy 1']!.writeAsBytesSync([1, 2, 3, 4]);
        storage.files['keep 2']!.deleteSync();
      }
    };
    final gone = await copies.merge([
      for (final n in [1, 2, 3]) (keep: 'keep $n', remove: ['copy $n']),
    ]);
    expect(gone, (gone: 1, changed: 2, unread: 0));
    verify(() => assets.deleteLocal(['copy 3'])).called(1);
  });

  test('a copy that is backed up is kept before others, and a favorite stays one', () async {
    final chosen = await ctx.newLocalAlbum(name: 'WhatsApp Images', backupSelection: .selected);
    final camera = await ctx.newLocalAlbum(name: 'Camera', backupSelection: .excluded);
    await ctx.newLocalAsset(id: '1', checksum: 'same', type: .image, isFavorite: true);
    await ctx.newLocalAsset(id: '2', checksum: 'same', type: .image, isFavorite: false);
    await ctx.newLocalAlbumAsset(albumId: camera.id, assetId: '1');
    await ctx.newLocalAlbumAsset(albumId: chosen.id, assetId: '2');
    expect((await copies.find()).single.map((copy) => copy.asset.id), ['2', '1']);

    // the person wants the other one: it would never be sent
    expect(
      await copies.outsideBackup([
        (keep: '1', remove: ['2']),
      ]),
      {'1'},
    );
    expect(
      await copies.outsideBackup([
        (keep: '2', remove: ['1']),
      ]),
      isEmpty,
    );
    final user = await ctx.newUser();
    await ctx.newRemoteAsset(ownerId: user.id, checksum: 'same');
    expect(
      await copies.outsideBackup([
        (keep: '1', remove: ['2']),
      ]),
      isEmpty,
      reason: 'Drime has it',
    );

    for (final id in ['1', '2']) {
      storage.files[id] = File('${directory.path}/$id')..writeAsBytesSync([1]);
    }
    var mayLike = false;
    when(() => nativeSync.setFavorites(any(), any(), any())).thenAnswer((_) async => mayLike);
    final work = [
      (keep: '2', remove: ['1']),
    ];
    expect(await copies.merge(work), (gone: 0, changed: 1, unread: 0));
    mayLike = true;
    expect(await copies.merge(work), (gone: 1, changed: 0, unread: 0));
    verify(() => nativeSync.setFavorites(['2'], [], true)).called(2);
  });

  test('the files behind a photo are found by content, in every folder', () async {
    await ctx.newLocalAsset(id: 'camera', checksum: 'same');
    await ctx.newLocalAsset(id: 'chat', checksum: 'same');
    await ctx.newLocalAsset(id: 'other', checksum: 'other');
    final repository = LocalAssetRepository(ctx.db);
    expect(await repository.getIdsByChecksums(['same', 'missing']), ['camera', 'chat']);
    expect(await repository.getIdsByChecksums(const []), isEmpty);
  });

  test('photos with a place, for the trips', () async {
    final user = await ctx.newUser();
    Future<void> photo(String id, {double? latitude, DateTime? deletedAt, AssetVisibility? visibility}) async {
      await ctx.newRemoteAsset(
        id: id,
        ownerId: user.id,
        deletedAt: deletedAt,
        visibility: visibility ?? AssetVisibility.timeline,
      );
      await ctx.db
          .into(ctx.db.remoteExifEntity)
          .insert(
            RemoteExifEntityCompanion.insert(
              assetId: id,
              latitude: Value(latitude),
              longitude: Value(latitude),
              city: const Value('Rome'),
            ),
          );
    }

    await photo('here', latitude: 41.9);
    await photo('nowhere');
    await photo('removed', latitude: 41.9, deletedAt: DateTime(2026));
    await photo('hidden', latitude: 41.9, visibility: AssetVisibility.locked);
    await photo('archived', latitude: 41.9, visibility: AssetVisibility.archive);
    final found = await RemoteAssetRepository(ctx.db).getPlacedAssets(user.id);
    expect(found.map((photo) => (photo.asset.id, photo.lat, photo.city)), [('here', 41.9, 'Rome')]);
  });
}
