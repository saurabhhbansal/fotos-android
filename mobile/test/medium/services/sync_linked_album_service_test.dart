import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/sync_linked_album.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';
import '../../service.mocks.dart';
import '../service_context.dart';

class _FakeUser extends Fake implements UserDto {}

void main() {
  setUpAll(() => registerFallbackValue(_FakeUser()));

  late MediumServiceContext ctx;
  late MockAlbumApiRepository albumApi;
  late SyncLinkedAlbumService sut;

  setUp(() {
    ctx = MediumServiceContext();
    albumApi = MockAlbumApiRepository();
    sut = SyncLinkedAlbumService(
      ctx.db.localAlbumRepository,
      ctx.db.remoteAlbumRepository,
      albumApi,
      MockStoreService(),
    );
  });

  tearDown(() async {
    await ctx.dispose();
  });

  Future<List<String?>> links() async {
    final albums = await ctx.db.localAlbumRepository.getBackupAlbums();
    return albums.map((album) => album.linkedRemoteAlbumId).toList();
  }

  group('syncLinkedAlbums', () {
    test('restores the link and adds only the missing asset after a sync reset', () async {
      final user = await ctx.newUser();
      final album = await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id);
      final localAlbum = await ctx.newLocalAlbum(
        name: 'Camera',
        backupSelection: .selected,
        linkedRemoteAlbumId: album.id,
      );
      final oldPhoto = await ctx.newLocalAsset();
      final newPhoto = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: localAlbum.id, assetId: oldPhoto.id);
      await ctx.newLocalAlbumAsset(albumId: localAlbum.id, assetId: newPhoto.id);

      await ctx.db.syncStreamRepository.reset();
      expect(await links(), [null]);

      await ctx.newUser(id: user.id);
      await ctx.newRemoteAlbum(id: album.id, name: 'Camera', ownerId: user.id);
      final oldAsset = await ctx.newRemoteAsset(ownerId: user.id, checksum: oldPhoto.checksum);
      final newAsset = await ctx.newRemoteAsset(ownerId: user.id, checksum: newPhoto.checksum);
      await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: oldAsset.id);
      when(
        () => albumApi.addAssets(album.id, [newAsset.id]),
      ).thenAnswer((_) async => (added: [newAsset.id], failed: <String>[]));

      await sut.syncLinkedAlbums(user.id);

      expect(await links(), [album.id]);
      verify(() => albumApi.addAssets(album.id, [newAsset.id])).called(1);
      final albumAssets = await ctx.db.remoteAlbumRepository.getAssets(album.id);
      expect(albumAssets.map((asset) => asset.id), unorderedEquals([oldAsset.id, newAsset.id]));
    });

    test('links two local albums with the same name to the same server album', () async {
      final user = await ctx.newUser();
      final album = await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id);
      await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected);
      await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected);

      await sut.syncLinkedAlbums(user.id);

      expect(await links(), [album.id, album.id]);
    });

    test('does not guess between two server albums with the same name', () async {
      final user = await ctx.newUser();
      await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id, createdAt: DateTime(2026));
      await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id, createdAt: DateTime(2025));
      await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected);

      await sut.syncLinkedAlbums(user.id);

      expect(await links(), [null]);
      verifyZeroInteractions(albumApi);
    });

    test('does not link to an album shared by another user', () async {
      final user = await ctx.newUser();
      final other = await ctx.newUser();
      final album = await ctx.newRemoteAlbum(name: 'Camera', ownerId: other.id);
      await ctx.db.remoteAlbumRepository.addUsers(album.id, [user.id]);
      await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected);

      await sut.syncLinkedAlbums(user.id);

      expect(await links(), [null]);
      verifyZeroInteractions(albumApi);
    });
  });

  group('an album shared through Drime', () {
    const shared = '00000000-0000-4000-8005-0000000000aa';
    late String user;
    late String camera;

    setUp(() async {
      user = (await ctx.newUser()).id;
      await ctx.newRemoteAlbum(id: shared, name: 'Camera', ownerId: user, createdAt: DateTime(2026));
      camera = (await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected)).id;
      final photo = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: camera, assetId: photo.id);
      await ctx.newRemoteAsset(ownerId: user, checksum: photo.checksum);
    });

    Future<void> manage() async => sut.manageLinkedAlbums(await ctx.db.localAlbumRepository.getBackupAlbums(), user);

    test('is not taken for the one of the library with the same name', () async {
      final own = await ctx.newRemoteAlbum(name: 'Camera', ownerId: user, createdAt: DateTime(2025));
      await manage();
      expect(await links(), [own.id]);

      await ctx.db.localAlbumRepository.unlinkRemoteAlbum(camera);
      when(() => albumApi.addAssets(own.id, any())).thenAnswer((_) async => (added: <String>[], failed: <String>[]));
      await sut.syncLinkedAlbums(user);
      expect(await links(), [own.id]);
      verifyNever(() => albumApi.addAssets(shared, any()));
    });

    test('is not linked when it is the only one with that name', () async {
      await sut.syncLinkedAlbums(user);
      expect(await links(), [null]);
      verifyZeroInteractions(albumApi);
    });

    test('is unlinked when an earlier version linked it, and gets no more photos', () async {
      await ctx.db.localAlbumRepository.linkRemoteAlbum(camera, shared);
      await sut.syncLinkedAlbums(user);
      expect(await links(), [null]);
      verifyZeroInteractions(albumApi);
    });
  });

  test('a photo taken out of its album stays out, also when it comes with new ones', () async {
    final user = await ctx.newUser();
    final album = await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id);
    final folder = await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected, linkedRemoteAlbumId: album.id);
    Future<String> photo() async {
      final local = await ctx.newLocalAsset();
      await ctx.newLocalAlbumAsset(albumId: folder.id, assetId: local.id);
      return (await ctx.newRemoteAsset(ownerId: user.id, checksum: local.checksum)).id;
    }

    when(
      () => albumApi.addAssets(album.id, any()),
    ).thenAnswer((call) async => (added: [...call.positionalArguments[1] as Iterable<String>], failed: <String>[]));
    final first = await photo();
    await sut.syncLinkedAlbums(user.id);
    await ctx.db.remoteAlbumRepository.removeAssets(album.id, [first]);
    final second = await photo();
    await sut.syncLinkedAlbums(user.id);

    final inAlbum = await ctx.db.remoteAlbumRepository.getAssets(album.id);
    expect(inAlbum.map((asset) => asset.id), [second]);
  });

  test('an album that was deleted comes back only when it is asked for', () async {
    final user = await ctx.newUser();
    final folder = await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected);
    final photo = await ctx.newLocalAsset();
    await ctx.newLocalAlbumAsset(albumId: folder.id, assetId: photo.id);
    final asset = await ctx.newRemoteAsset(ownerId: user.id, checksum: photo.checksum);
    final album = await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id);
    when(() => albumApi.addAssets(album.id, any())).thenAnswer((_) async => (added: [asset.id], failed: <String>[]));
    await sut.syncLinkedAlbums(user.id);
    await ctx.db.remoteAlbumRepository.deleteAlbum(album.id);

    Future<void> manage({bool asks = false}) async =>
        sut.manageLinkedAlbums(await ctx.db.localAlbumRepository.getBackupAlbums(), user.id, asks: asks);
    await manage();
    await manage();
    verifyNever(() => albumApi.createDriftAlbum(any(), any(), assetIds: any(named: 'assetIds')));
    expect(await ctx.db.remoteAlbumRepository.wasLinked(folder.id), true);
    try {
      await manage(asks: true);
    } catch (_) {}
    expect(await ctx.db.remoteAlbumRepository.wasLinked(folder.id), false, reason: 'the way is free for a new one');
  });

  test('photos put into an album before their backup join it as soon as Drime has them', () async {
    final user = await ctx.newUser();
    final album = await ctx.newRemoteAlbum(name: 'Goa', ownerId: user.id);
    final sent = await ctx.newLocalAsset();
    final waits = await ctx.newLocalAsset();
    final albums = ctx.db.remoteAlbumRepository;
    expect(await albums.hasWishes(), false);
    await albums.addWishes(album.id, [sent.toDto(), waits.toDto()]);
    expect(await albums.hasWishes(), true);
    await sut.fulfilWishes(user.id);
    verifyZeroInteractions(albumApi);

    final asset = await ctx.newRemoteAsset(ownerId: user.id, checksum: sent.checksum);
    when(
      () => albumApi.addAssets(album.id, {asset.id}),
    ).thenAnswer((_) async => (added: [asset.id], failed: <String>[]));
    await sut.fulfilWishes(user.id);
    expect((await albums.getAssets(album.id)).map((asset) => asset.id), [asset.id]);
    expect((await albums.watchWishes(album.id).first).map((asset) => asset.id), [waits.id]);
    await ctx.db.localAlbumRepository.getAll();
    await ctx.db.localAssetEntity.deleteWhere((row) => row.id.equals(waits.id));
    expect(await albums.hasWishes(), false, reason: 'the photo is gone from the phone');
  });

  group('manageLinkedAlbums', () {
    test('links to the newest of two server albums with the same name', () async {
      final user = await ctx.newUser();
      final newest = await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id, createdAt: DateTime(2026));
      await ctx.newRemoteAlbum(name: 'Camera', ownerId: user.id, createdAt: DateTime(2025));
      await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected);

      await sut.manageLinkedAlbums(await ctx.db.localAlbumRepository.getBackupAlbums(), user.id);

      expect(await links(), [newest.id]);
    });
  });
}
