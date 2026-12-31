import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/infrastructure/repositories/backup.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/utils/option.dart';

import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late BackupRepository sut;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await SettingsRepository.ensureInitialized(MediumRepositoryContext().db);
  });

  setUp(() {
    ctx = MediumRepositoryContext();
    sut = BackupRepository(ctx.db);
  });

  tearDown(() async {
    await ctx.dispose();
  });

  group('getAllCounts', () {
    late String userId;

    setUp(() async {
      final user = await ctx.newUser();
      userId = user.id;
    });

    test('returns zeros when no albums exist', () async {
      final result = await sut.getAllCounts(userId);
      expect(result.total, 0);
      expect(result.remainder, 0);
      expect(result.processing, 0);
    });

    test('returns zeros when no selected albums exist', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.none);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 0);
      expect(result.remainder, 0);
      expect(result.processing, 0);
    });

    test('counts asset in selected album as total and remainder', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 1);
      expect(result.remainder, 1);
      expect(result.processing, 0);
    });

    test('a small copy that is shown without its original is not sent as one', () async {
      final album = await ctx.newLocalAlbum(backupSelection: .selected);
      final copy = await ctx.newLocalAsset(name: 'IMG_1 (Drime preview).jpg');
      final photo = await ctx.newLocalAsset(name: 'IMG_2.jpg');
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: copy.id);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: photo.id);
      final counts = await sut.getAllCounts(userId);
      expect((counts.total, counts.remainder), (1, 1));
      expect((await sut.getCandidates(userId)).map((asset) => asset.id), [photo.id]);
    });

    test('backed up asset reduces remainder', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final remote = await ctx.newRemoteAsset(ownerId: userId);
      final local = await ctx.newLocalAsset(checksum: remote.checksum);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: local.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 1);
      expect(result.remainder, 0);
      expect(result.processing, 0);
    });

    test('asset with null checksum is counted as processing', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset(checksumOption: const Option.none());
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 1);
      expect(result.remainder, 1);
      expect(result.processing, 1);
    });

    test('asset in excluded album is not counted even if also in selected album', () async {
      final selectedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final excludedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.excluded);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: asset.id);
      await ctx.newLocalAlbumAsset(albumId: excludedAlbum.id, assetId: asset.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 0);
      expect(result.remainder, 0);
    });

    test('counts assets across multiple selected albums without duplicates', () async {
      final album1 = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final album2 = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset();
      // Same asset in two selected albums
      await ctx.newLocalAlbumAsset(albumId: album1.id, assetId: asset.id);
      await ctx.newLocalAlbumAsset(albumId: album2.id, assetId: asset.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 1);
    });

    test('backed up asset for different user is still counted as remainder', () async {
      final otherUser = await ctx.newUser();
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final remote = await ctx.newRemoteAsset(ownerId: otherUser.id);
      final local = await ctx.newLocalAsset(checksum: remote.checksum);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: local.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 1);
      expect(result.remainder, 1);
    });

    test('mixed assets produce correct combined counts', () async {
      final selectedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);

      // backed up
      final remote1 = await ctx.newRemoteAsset(ownerId: userId);
      final local1 = await ctx.newLocalAsset(checksum: remote1.checksum);
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: local1.id);

      // not backed up, has checksum
      final local2 = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: local2.id);

      // processing (null checksum)
      final local3 = await ctx.newLocalAsset(checksumOption: const Option.none());
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: local3.id);

      final result = await sut.getAllCounts(userId);
      expect(result.total, 3);
      expect(result.remainder, 2); // local2 + local3
      expect(result.processing, 1); // local3
    });
  });

  group('getCandidates', () {
    late String userId;

    setUp(() async {
      final user = await ctx.newUser();
      userId = user.id;
    });

    test('returns empty list when no selected albums exist', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.none);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      final result = await sut.getCandidates(userId);
      expect(result, isEmpty);
    });

    test('returns asset in selected album that is not backed up', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      final result = await sut.getCandidates(userId);
      expect(result.length, 1);
      expect(result.first.id, asset.id);
    });

    test('excludes asset already backed up for the same user', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final remote = await ctx.newRemoteAsset(ownerId: userId);
      final local = await ctx.newLocalAsset(checksum: remote.checksum);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: local.id);

      final result = await sut.getCandidates(userId);
      expect(result, isEmpty);
    });

    test('includes asset backed up for a different user', () async {
      final otherUser = await ctx.newUser();
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final remote = await ctx.newRemoteAsset(ownerId: otherUser.id);
      final local = await ctx.newLocalAsset(checksum: remote.checksum);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: local.id);

      final result = await sut.getCandidates(userId);
      expect(result.length, 1);
      expect(result.first.id, local.id);
    });

    test('excludes asset in excluded album even if also in selected album', () async {
      final selectedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final excludedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.excluded);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: asset.id);
      await ctx.newLocalAlbumAsset(albumId: excludedAlbum.id, assetId: asset.id);

      final result = await sut.getCandidates(userId);
      expect(result, isEmpty);
    });

    test('excludes asset with null checksum when onlyHashed is true', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset(checksumOption: const Option.none());
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      final result = await sut.getCandidates(userId);
      expect(result, isEmpty);
    });

    test('includes asset with null checksum when onlyHashed is false', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset(checksumOption: const Option.none());
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      final result = await sut.getCandidates(userId, onlyHashed: false);
      expect(result.length, 1);
      expect(result.first.id, asset.id);
    });

    test('returns assets ordered by createdAt descending', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset1 = await ctx.newLocalAsset(createdAt: DateTime(2024, 1, 1));
      final asset2 = await ctx.newLocalAsset(createdAt: DateTime(2024, 3, 1));
      final asset3 = await ctx.newLocalAsset(createdAt: DateTime(2024, 2, 1));
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset1.id);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset2.id);
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset3.id);

      final result = await sut.getCandidates(userId);
      expect(result.map((a) => a.id).toList(), [asset2.id, asset3.id, asset1.id]);
    });

    test('does not return duplicate when asset is in multiple selected albums', () async {
      final album1 = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final album2 = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: album1.id, assetId: asset.id);
      await ctx.newLocalAlbumAsset(albumId: album2.id, assetId: asset.id);

      final result = await sut.getCandidates(userId);
      expect(result.length, 1);
      expect(result.first.id, asset.id);
    });

    test('marks an asset only when the saved server list does not accept its upload extension', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final asset = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);

      expect(await sut.markIfUnsupported(asset.id, '.djvu'), isFalse);

      await SettingsRepository.instance.write(SettingsKey.supportedFileExtensions, {'.jpg', '.mp4'});
      addTearDown(() => SettingsRepository.instance.clear([SettingsKey.supportedFileExtensions]));

      expect(await sut.markIfUnsupported(asset.id, '.JPG'), isFalse);
      expect(await sut.getCandidates(userId), hasLength(1));

      expect(await sut.markIfUnsupported(asset.id, ''), isTrue);
      expect(await sut.markIfUnsupported(asset.id, '.mpv'), isTrue);
      expect(await sut.getCandidates(userId), isEmpty);
    });

    test('leaves marked assets out until the marks are cleared, unless they are on the server', () async {
      final album = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final photo = await ctx.newLocalAsset();
      final scan = await ctx.newLocalAsset(unsupported: true);
      final remote = await ctx.newRemoteAsset(ownerId: userId);
      final uploaded = await ctx.newLocalAsset(checksum: remote.checksum, unsupported: true);
      for (final asset in [photo, scan, uploaded]) {
        await ctx.newLocalAlbumAsset(albumId: album.id, assetId: asset.id);
      }

      expect(await sut.getAllCounts(userId), (total: 2, remainder: 1, processing: 0));
      expect((await sut.getCandidates(userId)).map((asset) => asset.id), [photo.id]);

      await sut.clearUnsupported();

      expect(await sut.getAllCounts(userId), (total: 3, remainder: 2, processing: 0));
      expect((await sut.getCandidates(userId)).map((asset) => asset.id), unorderedEquals([photo.id, scan.id]));
    });
  });

  group('what was deleted in Drime', () {
    late String userId;

    setUp(() async {
      userId = (await ctx.newUser()).id;
      final album = await ctx.newLocalAlbum(id: 'album', backupSelection: BackupSelection.selected);
      for (final id in ['a', 'b']) {
        await ctx.newLocalAsset(id: id, checksum: id);
        await ctx.newLocalAlbumAsset(albumId: album.id, assetId: id);
      }
    });

    Future<List<String>> candidates([String? account]) async =>
        [for (final asset in await sut.getCandidates(account ?? userId)) asset.id]..sort();
    Future<List<String>> deleted([String? account]) async => [
      for (final asset in await sut.watchDeletedInDrime(account ?? userId).first) asset.id,
    ];
    Future<void> gone(String id) => (ctx.db.remoteAssetEntity.delete()..where((row) => row.id.equals(id))).go();

    test('is not sent again, but shown, also when the listing is made anew', () async {
      await ctx.newRemoteAsset(id: 'remote', ownerId: userId, checksum: 'a');
      expect(await candidates(), ['b']);
      expect(await deleted(), isEmpty);

      // Drime gives a file in its trash another checksum in the app's list
      await (ctx.db.remoteAssetEntity.update()..where((row) => row.id.equals('remote'))).write(
        RemoteAssetEntityCompanion(checksum: const Value('trashed:1'), deletedAt: Value(DateTime(2026))),
      );
      expect(await candidates(), ['b']);
      expect(await deleted(), ['a']);
      expect(await sut.getAllCounts(userId), (total: 1, remainder: 1, processing: 0));

      await gone('remote');
      expect(await deleted(), ['a']);

      // sent by hand
      await ctx.newRemoteAsset(id: 'again', ownerId: userId, checksum: 'a');
      expect(await deleted(), isEmpty);
      expect((await ctx.db.select(ctx.db.backedUpAssetEntity).get()).single.remoteId, 'again');
    });

    test('is known when the file was read after the item', () async {
      await ctx.newRemoteAsset(id: 'remote', ownerId: userId, checksum: 'later');
      await ctx.newLocalAsset(id: 'c', checksumOption: const .none());
      await ctx.newLocalAlbumAsset(albumId: 'album', assetId: 'c');
      await ctx.db.localAssetRepository.updateHashes({'c': 'later'});
      await gone('remote');
      expect(await deleted(), ['c']);
      expect(await candidates(), ['a', 'b']);
    });

    test('a file that was edited since is a new photo', () async {
      await ctx.newRemoteAsset(id: 'remote', ownerId: userId, checksum: 'a');
      await gone('remote');
      await ctx.db.localAssetRepository.updateHashes({'a': 'edited'});
      expect(await candidates(), ['a', 'b']);
      expect(await deleted(), isEmpty);
    });

    test('says nothing about another account', () async {
      final other = (await ctx.newUser()).id;
      await ctx.newRemoteAsset(id: 'remote', ownerId: userId, checksum: 'a');
      await gone('remote');
      expect(await candidates(other), ['a', 'b']);
      expect(await deleted(other), isEmpty);
    });

    test('what the app itself deleted is sent when it comes back out of the trash of the phone', () async {
      await ctx.newRemoteAsset(id: 'remote a', ownerId: userId, checksum: 'a');
      await ctx.newRemoteAsset(id: 'remote b', ownerId: userId, checksum: 'b');
      await ctx.db.localAssetRepository.deleteAssets(['a']);
      await gone('remote a');
      await gone('remote b');
      await ctx.db.localAssetRepository.forgetBackups(['remote a', 'remote b']);

      await ctx.newLocalAsset(id: 'a', checksum: 'a');
      await ctx.newLocalAlbumAsset(albumId: 'album', assetId: 'a');
      expect(await candidates(), ['a']);
      expect(await deleted(), ['b'], reason: 'its file never left');
    });
  });
}
