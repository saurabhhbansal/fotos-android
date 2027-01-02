import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';

import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late FreedAssetRepository sut;

  setUp(() async {
    ctx = MediumRepositoryContext();
    sut = FreedAssetRepository(ctx.db);
    await ctx.newAuthUser(id: 'me');
  });

  tearDown(() => ctx.dispose());

  test('keeps what a photo was, where it was and when it left', () async {
    final taken = DateTime.utc(2025, 3, 4, 5, 6, 7);
    final folder = await ctx.newLocalAlbum(id: 'album', name: 'Camera');
    await ctx.newLocalAsset(id: '7', name: 'IMG_7.jpg', checksum: 'sum', createdAt: taken);
    await ctx.newLocalAlbumAsset(albumId: folder.id, assetId: '7');

    await sut.add(await sut.describe({'7': 'remote', 'gone already': 'other'}));
    await sut.setCopy('7', (id: '70', size: 1234));
    await ctx.db.localAssetRepository.deleteAssets(['7']);

    final [asset] = await sut.get(['remote', 'other']);
    expect(
      asset,
      FreedAsset(
        id: '7',
        remoteId: 'remote',
        checksum: 'sum',
        name: 'IMG_7.jpg',
        albumId: 'album',
        albumName: 'Camera',
        takenAt: taken,
        freedAt: asset.freedAt,
        copyId: '70',
        copySize: 1234,
      ),
    );
    expect(DateTime.now().difference(asset.freedAt!), lessThan(const Duration(minutes: 1)));
  });

  test('names the small copies of hidden photos', () async {
    await ctx.newUser(id: 'me');
    for (final (id, isLocked, copy) in [('a', true, true), ('b', false, true), ('c', true, false)]) {
      await ctx.newRemoteAsset(id: 'remote $id', ownerId: 'me', visibility: isLocked ? .locked : .timeline);
      await ctx.newLocalAsset(id: id, checksum: id);
      await sut.add(await sut.describe({id: 'remote $id'}));
      if (copy) {
        await sut.setCopy(id, (id: 'copy $id', size: 1));
      }
    }
    expect(await sut.getHidden(), ['remote a']);
  });

  test('tells which small copy shows an item, not of a hidden one', () async {
    for (final id in ['1', '2', '3']) {
      await ctx.newLocalAsset(id: id, checksum: 'sum $id');
      await sut.add(await sut.describe({id: 'r$id'}), hidden: id == '3' ? HiddenForm.smallCopy : null);
    }
    await sut.setCopy('1', (id: '10', size: 1));
    await sut.setCopy('3', (id: '30', size: 1));

    expect(await sut.watchCopies().first, {'r1': '10'});
  });

  test('knows what Hide took, once the photo is shown again', () async {
    await ctx.newUser(id: 'me');
    for (final (id, isLocked) in [('a', true), ('b', false), ('c', false)]) {
      await ctx.newRemoteAsset(id: 'remote $id', ownerId: 'me', visibility: isLocked ? .locked : .timeline);
      await ctx.newLocalAsset(id: id, checksum: id);
      final records = await sut.describe({id: 'remote $id'});
      await sut.add(records, hidden: id == 'c' ? null : HiddenForm.original);
    }
    expect((await sut.getUnhidden()).map((asset) => (asset.id, asset.hidden)), [('b', HiddenForm.original)]);

    await sut.setHidden(['remote c', 'remote b'], HiddenForm.smallCopy);
    expect((await sut.getUnhidden()).map((asset) => asset.hidden), unorderedEquals(HiddenForm.values));
    await sut.endHidden('remote c');
    await sut.forget(['remote b']);
    expect(await sut.getUnhidden(), isEmpty);
    expect(await sut.get(['remote c']), hasLength(1));
  });

  test('notes a photo ahead of its removal without touching what is known of it', () async {
    for (final id in ['1', '2']) {
      await ctx.newLocalAsset(id: id, checksum: 'sum $id');
    }
    await sut.add(await sut.describe({'1': 'r1'}));
    await sut.setCopy('1', (id: '10', size: 1));

    expect(await sut.addAhead(await sut.describe({'1': 'r1', '2': 'r2'})), {'2'});
    expect((await sut.get(['r1'])).single.copyId, '10');
    await sut.remove({'2'});
    expect(await sut.get(['r2']), isEmpty);
  });

  test('a removal that never happened is no removal, also once the photo is deleted by hand', () async {
    await ctx.newUser(id: 'me');
    for (final id in ['stays', 'went', 'asked', 'copied']) {
      await ctx.newRemoteAsset(id: 'r $id', ownerId: 'me');
      await ctx.newLocalAsset(id: id, checksum: id);
      await sut.addAhead([
        for (final record in await sut.describe({id: 'r $id'})) record.withCopyDue(),
      ]);
    }
    await sut.setCopy('copied', (id: '70', size: 1));
    await ctx.db.localAssetRepository.deleteAssets(['went']);

    // the next start, while Android asks about another one
    await sut.dropStillHere(except: {'asked'});
    expect(await sut.getOriginalsTaken(), {'r went', 'r asked', 'r copied'});

    // weeks later the person deletes them in the gallery
    await ctx.db.localAssetRepository.deleteAssets(['stays']);
    expect((await sut.getCopyDue()).map((asset) => asset.id), ['went']);
    expect(await sut.countAway(), 1);
  });

  test('tells which originals are only in Drime', () async {
    await ctx.newUser(id: 'me');
    for (final (id, isLocked) in [('a', false), ('b', false), ('c', true)]) {
      await ctx.newRemoteAsset(id: 'remote $id', ownerId: 'me', visibility: isLocked ? .locked : .timeline);
      await ctx.newLocalAsset(id: id, checksum: id);
      final records = await sut.describe({id: 'remote $id'});
      await sut.add([for (final record in records) record.withCopyDue()]);
    }
    await sut.add([
      FreedAsset(
        id: '${FreedAssetRepository.editPrefix}9',
        remoteId: 'remote edited',
        checksum: 'edited',
        name: 'd (edited).jpg',
        takenAt: DateTime.utc(2025),
        copyId: '9',
      ),
    ]);
    // b is still on the phone
    await ctx.db.localAssetRepository.deleteAssets(['a', 'c']);

    expect(await sut.getOriginalsTaken(), {'remote a', 'remote b', 'remote c'});
    expect(await sut.countAway(), 2);
    // none of the hidden one, which is not to be seen
    expect((await sut.getCopyDue()).map((asset) => asset.id), ['a']);
    await sut.setCopy('a', (id: 'copy', size: 1));
    expect(await sut.getCopyDue(), isEmpty);
  });

  test('another account does not see it, and does not take its small copy for an unknown one', () async {
    await ctx.newLocalAsset(id: '7', checksum: 'sum');
    await sut.add(await sut.describe({'7': 'remote'}));
    await sut.setCopy('7', (id: '70', size: 1));

    await ctx.db.authUserEntity.deleteAll();
    await ctx.newAuthUser(id: 'somebody else');
    await sut.forget(['remote']);

    expect(await sut.get(['remote']), isEmpty);
    expect(await sut.getCopyIds(), {'70'});

    await ctx.db.authUserEntity.deleteAll();
    await ctx.newAuthUser(id: 'me');
    expect(await sut.get(['remote']), hasLength(1));
  });

  test('the record goes when the photo is back, but not while its small copy is still there', () async {
    for (final id in ['1', '2']) {
      await ctx.newLocalAsset(id: id, checksum: 'sum $id');
    }
    await sut.add(await sut.describe({'1': 'r1', '2': 'r2'}));
    await sut.setCopy('2', (id: '20', size: 1));

    await sut.forget(['r1', 'r2']);
    expect((await sut.get(['r1', 'r2'])).map((asset) => asset.remoteId), ['r2']);

    await sut.forgetCopies(['20']);
    await sut.forget(['r2']);
    expect(await sut.get(['r2']), isEmpty);
  });
}
