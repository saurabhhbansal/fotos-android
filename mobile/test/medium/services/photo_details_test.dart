import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/drime/phone_details.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_exif.repository.dart';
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
    await sut.sendWaitingCaptions(user.id);
    verifyNever(() => api.updateDescription(any(), any()));

    final remote = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'sum');
    await ctx.newRemoteExif(assetId: remote.id);
    await sut.sendWaitingCaptions(user.id);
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
    await sut.sendWaitingCaptions(user.id);
    verify(() => api.updateDescription(remote.id, 'Kept')).called(2);
    expect(await RemoteAlbumRepository(ctx.db).hasWishes(), isFalse);
  });
}
