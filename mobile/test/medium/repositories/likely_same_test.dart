import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/backup.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/timeline.repository.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../repository_context.dart';

/// Photos of the phone before their content was compared with Drime
void main() {
  late MediumRepositoryContext ctx;
  late LocalAssetRepository sut;
  late TimelineRepository timeline;
  late String me;
  late String camera;
  final noon = DateTime.utc(2026, 5, 1, 12);

  setUpAll(initializeDateFormatting);

  setUp(() async {
    ctx = MediumRepositoryContext();
    sut = LocalAssetRepository(ctx.db);
    timeline = TimelineRepository(ctx.db);
    me = (await ctx.newUser()).id;
    await ctx.newAuthUser(id: me);
    camera = (await ctx.newLocalAlbum(name: 'Camera', backupSelection: BackupSelection.selected)).id;
  });

  tearDown(() => ctx.dispose());

  Future<void> phone(String id, String name, {int size = 10, String? checksum, String? album}) async {
    await ctx.newLocalAsset(
      id: id,
      name: name,
      size: size,
      createdAt: noon,
      checksum: checksum,
      checksumOption: checksum == null ? const .none() : null,
    );
    await ctx.newLocalAlbumAsset(albumId: album ?? camera, assetId: id);
  }

  Future<void> drime(String id, String name, {int size = 10, String? checksum, AssetVisibility? visibility}) async {
    await ctx.newRemoteAsset(
      id: id,
      name: name,
      ownerId: me,
      createdAt: noon,
      checksum: checksum ?? 'drime:$id',
      visibility: visibility,
    );
    await ctx.newRemoteExif(assetId: id, fileSize: size);
  }

  Future<List<String>> shown() async {
    final query = timeline.main([me], .day);
    final assets = await query.assetSource(0, 100);
    final buckets = await query.bucketSource().first;
    expect(buckets.fold(0, (sum, bucket) => sum + bucket.assetCount), assets.length);
    return [for (final asset in assets) asset.remoteId ?? asset.localId!]..sort();
  }

  test('a photo of Drime shows once before its content is known, and twice when it turns out to be another', () async {
    await phone('p1', 'a.jpg');
    await phone('p2', 'b.jpg', size: 12);
    await phone('p3', 'c.jpg');
    await drime('d1', 'a.jpg', checksum: 'content of a');
    await drime('d2', 'b.heic', checksum: 'content of b');
    await sut.findLikelySame();
    expect(await shown(), ['d1', 'd2', 'p3']);

    // it can't be removed or hidden as that one
    expect(await sut.getRemoteIds(['p1', 'p2']), isEmpty);
    expect((await sut.getRemovalCandidates(me, DateTime.now())).assets, isEmpty);
    final photo = (await timeline.main([me], .day).assetSource(0, 9)).firstWhere((asset) => asset.remoteId == 'd1');
    expect(photo.localId, isNull);

    await sut.updateHashes({'p1': 'content of a', 'p2': 'something else'});
    expect(await shown(), ['d1', 'd2', 'p2', 'p3']);
    await sut.findLikelySame();
    expect(await shown(), ['d1', 'd2', 'p2', 'p3']);
    expect((await sut.getRemovalCandidates(me, DateTime.now())).assets.map((asset) => asset.id), ['p1']);
  });

  test('a file Drime has no hash of is one with the photo that was read, until it is compared', () async {
    await phone('p1', 'a.jpg', checksum: 'content');
    await drime('d1', 'a.jpg');
    await sut.findLikelySame();
    expect(await shown(), ['d1']);

    final backup = BackupRepository(ctx.db);
    expect(await backup.getAllCounts(me), (total: 1, remainder: 0, processing: 0));
    // the backup compares it all the same
    expect((await backup.getCandidates(me)).map((asset) => asset.id), ['p1']);
    expect((await sut.getRemovalCandidates(me, DateTime.now())).assets, isEmpty);
  });

  test('deleted in Drime, the photo of the phone shows again', () async {
    await phone('p1', 'a.jpg');
    await drime('d1', 'a.jpg');
    await sut.findLikelySame();
    await ctx.db.customStatement("UPDATE remote_asset_entity SET deleted_at = '2026-06-01T00:00:00.000Z'");
    expect(await shown(), ['p1']);
  });

  test('a hidden photo in a folder that was never read does not come to light', () async {
    final chat = (await ctx.newLocalAlbum(name: 'Chat')).id;
    await phone('renamed', 'x.jpg', size: 77, album: chat);
    await phone('other size', 'secret.jpg', size: 5, album: chat);
    await phone('else', 'y.jpg', size: 6, album: chat);
    await drime('d1', 'something.jpg', size: 77, checksum: 'one', visibility: AssetVisibility.locked);
    await drime('d2', 'secret.jpg', size: 8, checksum: 'two', visibility: AssetVisibility.locked);
    await sut.findLikelySame();
    expect(await shown(), ['else']);
    final inFolder = await timeline.localAlbum(chat, .day).assetSource(0, 9);
    expect(inFolder.map((asset) => asset.localId), ['else']);
    final albums = await LocalAlbumRepository(ctx.db).getAll();
    expect(albums.firstWhere((album) => album.id == chat).assetCount, 1);

    // read, they turn out to be something else
    await sut.updateHashes({'renamed': 'r', 'other size': 'o'});
    expect(await shown(), ['else', 'other size', 'renamed']);
  });

  test('all folders are read, those of the backup first, without those excluded from All Photos', () async {
    await ctx.newLocalAlbum(name: 'A chat');
    final excluded = await ctx.newLocalAlbum(name: 'B excluded');
    await ctx.newLocalAlbum(name: 'C not backed up', backupSelection: BackupSelection.excluded);
    await ctx.db.customStatement('UPDATE local_album_entity SET is_excluded_from_timeline = 1 WHERE id = ?', [
      excluded.id,
    ]);
    final albums = await LocalAlbumRepository(ctx.db).getAlbumsToHash();
    expect(albums.map((album) => album.name), ['Camera', 'A chat', 'C not backed up']);
  });
}
