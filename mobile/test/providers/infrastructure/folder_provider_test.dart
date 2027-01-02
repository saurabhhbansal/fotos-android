import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/models/folder/recursive_folder.model.dart';
import 'package:immich_mobile/providers/folder.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/services/folder.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../medium/repository_context.dart';

class _MockFolderService extends Mock implements FolderService {}

void main() {
  late MediumRepositoryContext ctx;
  late _MockFolderService service;
  late ProviderContainer container;
  const folder = RecursiveFolder(path: '', name: 'Camera', subfolders: []);
  const view = (folder: folder, order: SortOrder.asc);

  setUp(() async {
    ctx = MediumRepositoryContext();
    service = _MockFolderService();
    container = ProviderContainer(
      overrides: [driftProvider.overrideWithValue(ctx.db), folderServiceProvider.overrideWithValue(service)],
    );
    await ctx.newUser(id: 'me');
  });

  tearDown(() async {
    container.dispose();
    await ctx.dispose();
  });

  Future<RemoteAssetExif> photo(String id) async {
    await ctx.newRemoteAsset(id: id, ownerId: 'me', checksum: id);
    return RemoteAssetExif(
      id: id,
      name: '$id.jpg',
      ownerId: 'me',
      checksum: id,
      type: AssetType.image,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      isEdited: false,
      exifInfo: const ExifInfo(),
    );
  }

  test('a photo that is hidden from inside a folder leaves it at once', () async {
    final photos = [await photo('a'), await photo('b')];
    when(() => service.getFolderAssets(folder, SortOrder.asc)).thenAnswer((_) async => photos);
    final seen = <List<String>>[];
    container.listen(folderAssetsProvider(view), (_, now) {
      if (now.valueOrNull case final shown?) {
        seen.add([for (final asset in shown) asset.id]);
      }
    }, fireImmediately: true);
    await pumpEventQueue();

    await ctx.db.remoteAssetRepository.updateAssets(['a'], visibility: const .some(.locked));
    await pumpEventQueue();

    expect(seen, [
      ['a', 'b'],
      ['b'],
    ]);
  });

  test('a folder that could not be read is an error, not an empty one', () async {
    when(() => service.getFolderAssets(folder, SortOrder.asc)).thenAnswer((_) async => throw Exception('offline'));
    container.listen(folderAssetsProvider(view), (_, _) {});
    await pumpEventQueue();

    expect(container.read(folderAssetsProvider(view)).hasError, isTrue);
  });
}
