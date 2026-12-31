import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/data/db/main/table/app/settings.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/album.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';

import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late LocalAlbumRepository sut;

  setUp(() {
    ctx = MediumRepositoryContext();
    sut = LocalAlbumRepository(ctx.db);
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await ctx.dispose();
  });

  group('what to back up', () {
    LocalAlbum folder(String id) => LocalAlbum(id: id, name: 'Folder $id', updatedAt: DateTime(2026));

    Future<void> choose(BackupScope scope) async {
      await ctx.db
          .into(ctx.db.settingsEntity)
          .insertOnConflictUpdate(
            SettingsEntityCompanion.insert(key: SettingsKey.backupScope.name, value: .new(scope.write())),
          );
      await sut.applyBackupScope();
    }

    Future<Map<String, BackupSelection>> selections() async => {
      for (final album in await sut.getAll()) album.id: album.backupSelection,
    };

    test('without a choice nothing changes', () async {
      await sut.updateAll([folder('1')]);
      expect(await selections(), {'1': BackupSelection.none});
    });

    test('a new folder is backed up at once, whichever way it is found', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await sut.updateAll([folder('1'), folder('2')]);
      await choose(const BackupScope(leftOut: [(id: '2', name: 'Folder 2')]));
      await sut.updateAll([folder('1'), folder('2'), folder('3')]);
      await sut.upsert(folder('4'));
      expect(await selections(), {
        '1': BackupSelection.selected,
        '2': BackupSelection.excluded,
        '3': BackupSelection.selected,
        '4': BackupSelection.selected,
      });
      // what is gone from the phone leaves the list, what is left out stays known
      await sut.updateAll([folder('1')]);
      expect(await selections(), {'1': BackupSelection.selected, '2': BackupSelection.excluded});
      await sut.deleteAlbum('1');
      expect((await selections()).keys, ['2']);
    });

    test('where only some are chosen a new folder is not', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await sut.updateAll([folder('1'), folder('2')]);
      await choose(const BackupScope(only: true, chosen: [(id: '1', name: 'Folder 1')]));
      await sut.updateAll([folder('2'), folder('3')]);
      expect(await selections(), {'1': BackupSelection.selected, '2': BackupSelection.none, '3': BackupSelection.none});
    });
  });

  group('a folder that was renamed', () {
    late List<LocalAsset> photos;
    LocalAlbum folder(String id, String name) => LocalAlbum(id: id, name: name, updatedAt: DateTime(2026));

    Future<BackupScope> scope() async => BackupScope.read(
      (await (ctx.db.select(
        ctx.db.settingsEntity,
      )..where((row) => row.key.equals(SettingsKey.backupScope.name))).getSingle()).value,
    )!;

    Future<void> choose(BackupScope scope) => ctx.db
        .into(ctx.db.settingsEntity)
        .insertOnConflictUpdate(
          SettingsEntityCompanion.insert(key: SettingsKey.backupScope.name, value: .new(scope.write())),
        );

    List<LocalAsset> again(int count) => [
      for (final photo in photos.take(count)) photo.copyWith(id: 'new ${photo.id}'),
    ];

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      photos = [for (var i = 0; i < 4; i++) _localAsset('$i', updatedAt: DateTime(2025)).copyWith(name: 'IMG_$i.jpg')];
      await sut.upsert(folder('1', 'Private'), toUpsert: photos);
      await sut.upsert(folder('2', 'Camera'));
    });

    test('stays left out, and its photos are never among those to send', () async {
      await choose(const BackupScope(leftOut: [(id: '1', name: 'Private')]));
      final now = [folder('2', 'Camera'), folder('9', 'Secret')];
      await sut.lookForGone(now);
      await sut.upsert(now.last, toUpsert: again(4));
      expect(await scope(), const BackupScope(leftOut: [(id: '9', name: 'Secret')]));
      final album = (await sut.getAll()).firstWhere((album) => album.id == '9');
      expect(album.backupSelection, BackupSelection.excluded);
    });

    test('stays chosen, also when only the changes were read', () async {
      await choose(const BackupScope(only: true, chosen: [(id: '1', name: 'Private')]));
      final now = [folder('2', 'Camera'), folder('9', 'Secret')];
      await sut.lookForGone(now);
      await sut.updateAll(now);
      await sut.processDelta(
        updates: again(3),
        deletes: const [],
        assetAlbums: {
          for (final photo in again(3)) photo.id: ['9'],
        },
      );
      expect((await scope()).chosen, [(id: '9', name: 'Secret')]);
      final album = (await sut.getAll()).firstWhere((album) => album.id == '9');
      expect(album.backupSelection, BackupSelection.selected);
    });

    test('is not taken for a copy of it, nor for one with a few of its photos', () async {
      const chosen = BackupScope(only: true, chosen: [(id: '1', name: 'Private')]);
      await choose(chosen);
      await sut.lookForGone([folder('1', 'Private'), folder('9', 'Copy')]);
      await sut.upsert(folder('9', 'Copy'), toUpsert: again(4));
      expect(await scope(), chosen);
      await sut.lookForGone([folder('9', 'Copy'), folder('8', 'Few')]);
      await sut.upsert(folder('8', 'Few'), toUpsert: [again(1).single.copyWith(id: 'x')]);
      expect(await scope(), chosen);
    });

    test('another one with the name takes the place of one that is gone', () async {
      await choose(const BackupScope(only: true, chosen: [(id: '1', name: 'Private')]));
      await sut.updateAll([folder('2', 'Camera'), folder('7', 'Private')]);
      expect({for (final album in await sut.getAll()) album.id: album.backupSelection}['7'], BackupSelection.selected);
    });
  });

  group('upsert', () {
    final album = LocalAlbum(id: 'album', name: 'Camera', updatedAt: DateTime(2024));

    Future<({String? checksum, String? previousChecksum})> row(String id) async {
      final data = await ctx.db.managers.localAssetEntity.filter((row) => row.id.equals(id)).getSingle();
      return (checksum: data.checksum, previousChecksum: data.previousChecksum);
    }

    for (final (platform, scenario, before, edited, after) in [
      (
        TargetPlatform.android,
        'updatedAt changed clears the checksum and remembers it',
        (checksum: 'a', previousChecksum: null),
        _localAsset('edited', updatedAt: DateTime(2025)),
        (checksum: null, previousChecksum: 'a'),
      ),
      (
        TargetPlatform.android,
        'adjustmentTime changed keeps the checksum',
        (checksum: 'a', previousChecksum: null),
        _localAsset('edited', adjustmentTime: DateTime(2025)),
        (checksum: 'a', previousChecksum: null),
      ),
      (
        TargetPlatform.android,
        'updatedAt changed again before the upload keeps the uploaded checksum',
        (checksum: 'b', previousChecksum: 'a'),
        _localAsset('edited', updatedAt: DateTime(2025)),
        (checksum: null, previousChecksum: 'a'),
      ),
      (
        TargetPlatform.iOS,
        'adjustmentTime changed clears the checksum and remembers it',
        (checksum: 'a', previousChecksum: null),
        _localAsset('edited', adjustmentTime: DateTime(2025)),
        (checksum: null, previousChecksum: 'a'),
      ),
      (
        TargetPlatform.iOS,
        'updatedAt changed keeps the checksum',
        (checksum: 'a', previousChecksum: null),
        _localAsset('edited', updatedAt: DateTime(2025)),
        (checksum: 'a', previousChecksum: null),
      ),
      (
        TargetPlatform.iOS,
        'adjustmentTime changed again before the upload keeps the uploaded checksum',
        (checksum: 'b', previousChecksum: 'a'),
        _localAsset('edited', adjustmentTime: DateTime(2025)),
        (checksum: null, previousChecksum: 'a'),
      ),
    ]) {
      test('${platform.name}: $scenario', () async {
        debugDefaultTargetPlatformOverride = platform;
        await ctx.newLocalAsset(
          id: 'edited',
          checksum: before.checksum,
          previousChecksum: before.previousChecksum,
          width: edited.width,
          height: edited.height,
          updatedAt: DateTime(2024),
          adjustmentTime: DateTime(2024),
        );

        await sut.upsert(album, toUpsert: [edited]);

        expect(await row('edited'), after);
      });
    }

    test('android: previous follows the uploads across two edits', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final assets = LocalAssetRepository(ctx.db);
      await ctx.newLocalAsset(id: 'edited', checksum: 'a', updatedAt: DateTime(2024), adjustmentTime: DateTime(2024));

      await assets.updatePreviousChecksum('edited', 'a');
      await sut.upsert(album, toUpsert: [_localAsset('edited', updatedAt: DateTime(2025))]);
      expect(await row('edited'), (checksum: null, previousChecksum: 'a'));

      await assets.updateHashes({'edited': 'b'});
      await assets.updatePreviousChecksum('edited', 'b');
      await sut.upsert(album, toUpsert: [_localAsset('edited', updatedAt: DateTime(2026))]);
      expect(await row('edited'), (checksum: null, previousChecksum: 'b'));
    });
  });

  group('processDelta', () {
    test('clears the unsupported mark of a reported asset even when its updatedAt is the same', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await ctx.newLocalAsset(id: 'renamed', updatedAt: DateTime(2024), unsupported: true);
      await ctx.newLocalAsset(id: 'unreported', updatedAt: DateTime(2024), unsupported: true);

      await sut.processDelta(updates: [_localAsset('renamed')], deletes: [], assetAlbums: {});

      final rows = await ctx.db.managers.localAssetEntity.get();
      expect({for (final row in rows) row.id: row.unsupported}, {'renamed': false, 'unreported': true});
    });
  });

  group('with a synced asset', () {
    late LocalAlbum album;
    late LocalAsset asset;
    const checksum = 'checksum';

    Future<LocalAssetEntityData> assetInDb(String id) =>
        (ctx.db.select(ctx.db.localAssetEntity)..where((r) => r.id.equals(id))).getSingle();

    setUp(() async {
      album = (await ctx.newLocalAlbum()).toDto(assetCount: 1);
      asset = (await ctx.newLocalAsset(checksum: checksum, size: 1234, width: 12, height: 34)).toDto();
      await sut.upsert(album, toUpsert: [asset]);
    });

    group('upsert on Android', () {
      setUp(() => debugDefaultTargetPlatformOverride = .android);

      group('resets the checksum', () {
        test('when the size changed', () async {
          await sut.upsert(album, toUpsert: [asset.copyWith(size: 4567)]);
          expect((await assetInDb(asset.id)).checksum, isNull);
        });

        test('when the dimensions were swapped', () async {
          await sut.upsert(album, toUpsert: [asset.copyWith(width: 34, height: 12)]);
          expect((await assetInDb(asset.id)).checksum, isNull);
        });

        test('when the modified time changed', () async {
          final later = asset.updatedAt.add(const .new(minutes: 1));
          await sut.upsert(album, toUpsert: [asset.copyWith(updatedAt: later)]);
          expect((await assetInDb(asset.id)).checksum, isNull);
        });
      });

      group('keeps the checksum', () {
        test('when nothing changed', () async {
          await sut.upsert(album, toUpsert: [asset]);
          expect((await assetInDb(asset.id)).checksum, checksum);
        });

        test('when only the name changed', () async {
          await sut.upsert(album, toUpsert: [asset.copyWith(name: 'new-name')]);
          expect((await assetInDb(asset.id)).checksum, checksum);
        });

        test('when only the favourite flag changed', () async {
          await sut.upsert(album, toUpsert: [asset.copyWith(isFavorite: true)]);
          expect((await assetInDb(asset.id)).checksum, checksum);
        });

        test('when only the created time changed', () async {
          await sut.upsert(album, toUpsert: [asset.copyWith(createdAt: asset.createdAt.add(const .new(days: 1)))]);
          expect((await assetInDb(asset.id)).checksum, checksum);
        });
      });

      group('synced before the size was stored', () {
        setUp(() async {
          await ctx.db.update(ctx.db.localAssetEntity).write(const LocalAssetEntityCompanion(size: .new(null)));
        });

        Future<void> newRemoteWithExif({required String checksum, required int fileSize}) async {
          final user = await ctx.newUser();
          final remote = await ctx.newRemoteAsset(checksum: checksum, ownerId: user.id);
          await ctx.db
              .into(ctx.db.remoteExifEntity)
              .insert(RemoteExifEntityCompanion.insert(assetId: remote.id, fileSize: .new(fileSize)));
        }

        test('keeps the checksum when the server has it with the same size', () async {
          await newRemoteWithExif(checksum: checksum, fileSize: 1234);
          await sut.upsert(album, toUpsert: [asset]);
          expect((await assetInDb(asset.id)).checksum, checksum);
        });

        test('resets the checksum when the server has it with another size', () async {
          await newRemoteWithExif(checksum: checksum, fileSize: 999);
          await sut.upsert(album, toUpsert: [asset]);
          expect((await assetInDb(asset.id)).checksum, isNull);
        });

        test('resets the checksum when the server does not have it', () async {
          await sut.upsert(album, toUpsert: [asset]);
          expect((await assetInDb(asset.id)).checksum, isNull);
        });
      });

      test('refreshes the other fields while keeping the checksum', () async {
        final updated = asset.copyWith(name: 'new-name', isFavorite: true);
        await sut.upsert(album, toUpsert: [updated]);

        final row = await assetInDb(asset.id);
        expect(row.name, updated.name);
        expect(row.isFavorite, isTrue);
        expect(row.checksum, checksum);
      });
    });

    group('resetSync', () {
      test('marks every album as never synced so the next sync cannot skip it', () async {
        final other = await ctx.newLocalAlbum();
        await sut.resetSync();

        final rows = await ctx.db.select(ctx.db.localAlbumEntity).get();
        expect(rows, hasLength(2));
        expect(rows.map((a) => a.updatedAt), everyElement(kLocalAlbumNeverSynced));
        expect(rows.map((a) => a.id), containsAll([album.id, other.id]));
      });
    });
  });
}

LocalAsset _localAsset(String id, {DateTime? updatedAt, DateTime? adjustmentTime}) => LocalAsset(
  id: id,
  name: '$id.jpg',
  type: AssetType.image,
  createdAt: DateTime(2024),
  updatedAt: updatedAt ?? DateTime(2024),
  adjustmentTime: adjustmentTime ?? DateTime(2024),
  width: 100,
  height: 100,
  playbackStyle: AssetPlaybackStyle.image,
  isEdited: false,
);
