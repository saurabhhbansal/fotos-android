import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/phone_files.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:mocktail/mocktail.dart';

import '../medium/repository_context.dart';
import '../service.mocks.dart';

void main() {
  late MediumRepositoryContext ctx;
  late LocalAssetRepository localAssets;
  late MockNativeSyncApi native;
  late PhoneFiles sut;

  setUp(() {
    ctx = MediumRepositoryContext();
    localAssets = LocalAssetRepository(ctx.db);
    native = MockNativeSyncApi();
    sut = PhoneFiles(localAssets, native);
  });

  tearDown(() => ctx.dispose());

  /// What Android would read in these files
  void content(Map<String, String> hashes) => when(() => native.hashAssets(any())).thenAnswer(
    (call) async => [
      for (final id in call.positionalArguments.first as List<String>) HashResult(assetId: id, hash: hashes[id]),
    ],
  );

  test('a photo in a ticked and in an unticked folder is two files, also when it is known from Drime only', () async {
    final user = await ctx.newUser();
    final photo = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'same');
    await ctx.newRemoteExif(assetId: photo.id, fileSize: 500);
    final camera = await ctx.newLocalAlbum(name: 'Camera', backupSelection: .selected);
    final chat = await ctx.newLocalAlbum(name: 'Chat', backupSelection: .none);
    await ctx.newLocalAsset(id: '1', checksum: 'same', size: 500);
    await ctx.newLocalAsset(id: '2', checksumOption: const .none(), size: 500);
    await ctx.newLocalAsset(id: '3', checksumOption: const .none(), size: 500);
    await ctx.newLocalAsset(id: '4', checksumOption: const .none(), size: 501);
    await ctx.newLocalAlbumAsset(albumId: camera.id, assetId: '1');
    for (final id in ['2', '3', '4']) {
      await ctx.newLocalAlbumAsset(albumId: chat.id, assetId: id);
    }
    content({'2': 'same', '3': 'another'});

    await sut.readLike([(await ctx.db.remoteAssetRepository.get(photo.id))!]);

    expect(verify(() => native.hashAssets(captureAny())).captured.single, unorderedEquals(['2', '3']));
    expect(await localAssets.getIdsByChecksums(['same']), ['1', '2']);
  });

  test('finds the files of photos that another device hid', () async {
    final user = await ctx.newUser();
    final photo = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'same', visibility: .locked);
    await ctx.newRemoteExif(assetId: photo.id, fileSize: 500);
    await ctx.newLocalAsset(id: '1', checksumOption: const .none(), size: 500);
    content({'1': 'same'});

    expect(await sut.hidden(), {'1': photo.id});
  });
}
