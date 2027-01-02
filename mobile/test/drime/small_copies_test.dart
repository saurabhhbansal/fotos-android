import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
import '../medium/repository_context.dart';
import '../repository.mocks.dart';
import '../unit/factories/local_asset_factory.dart';

class _MockProof extends Mock implements DrimeProof {}

class _MockSmallCopies extends Mock implements SmallCopies {}

void main() {
  test('small copies go into the phone oldest first, whatever the order of the photos', () async {
    final repository = MockLocalAssetRepository();
    final media = MockAssetMediaRepository();
    final proof = _MockProof();
    final smallCopies = _MockSmallCopies();
    final freed = MockFreedAssetRepository();
    when(() => freed.describe(any())).thenAnswer((_) async => const []);
    when(() => freed.add(any())).thenAnswer((_) async {});
    when(() => freed.addAhead(any())).thenAnswer((_) async => const {});
    when(() => freed.remove(any())).thenAnswer((_) async {});
    when(() => freed.get(any())).thenAnswer((_) async => const []);
    when(smallCopies.partSize).thenAnswer((_) async => 500);
    when(() => freed.getEdited(any())).thenAnswer((_) async => const {});
    when(() => repository.getHidden(any())).thenAnswer((_) async => const {});
    final days = {'newest': 9, 'old': 2, 'twin b': 5, 'twin a': 5, 'oldest': 1};

    when(
      () => proof.proven(
        any(),
        uploaded: any(named: 'uploaded'),
        progress: any(named: 'progress'),
        isCancelled: any(named: 'isCancelled'),
        readBack: any(named: 'readBack'),
      ),
    ).thenAnswer((_) async {
      final file = (path: '/nowhere', size: 1, modified: DateTime(2026), changed: DateTime(2026));
      return {for (final id in days.keys) id: (remoteId: 'r$id', sha256: 's$id', file: file)};
    });
    when(
      () => proof.stillTrue(any(), any()),
    ).thenAnswer((call) async => (call.positionalArguments.first as Iterable<String>).toList());
    when(
      () => media.deleteAll(any(), trash: any(named: 'trash')),
    ).thenAnswer((invocation) async => (invocation.positionalArguments.first as List<String>).toList());
    when(() => repository.deleteAssets(any())).thenAnswer((_) async {});

    final kept = <String>[];
    for (final MapEntry(key: id, value: day) in days.entries) {
      final taken = DateTime(2026, 1, day);
      final asset = LocalAssetFactory.create(id: id).copyWith(createdAt: taken);
      final SmallCopy copy = (file: File('/nowhere/$id'), name: id, taken: taken, folder: 'DCIM/Camera');
      when(() => repository.getById(id)).thenAnswer((_) async => asset);
      when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
      when(() => smallCopies.keep(copy)).thenAnswer((_) async {
        kept.add(id);
        return null;
      });
    }

    final result = await CleanupService(
      repository,
      media,
      proof,
      smallCopies,
      freed,
      keepPreviews: (ids) async => ids.toSet(),
    ).removeStoredInDrime(days.keys.toList());

    expect(result, (deleted: 5, kept: 0));
    expect(kept, ['oldest', 'old', 'twin a', 'twin b', 'newest']);
  });

  group('the copy of the right photo goes', () {
    late MediumRepositoryContext context;
    late FreedAssetRepository freed;
    late _Phone phone;
    late SmallCopies sut;
    late String userId;
    final first = DateTime.utc(2024, 5, 1, 10);
    final second = DateTime.utc(2025, 8, 2, 20);

    setUp(() async {
      context = MediumRepositoryContext();
      freed = FreedAssetRepository(context.db);
      phone = _Phone();
      sut = SmallCopies(freed, phone: phone);
      userId = (await context.newUser()).id;
      await context.newAuthUser(id: userId);
    });

    tearDown(() => context.dispose());

    Future<void> newDrimePhoto(String id, String name, DateTime taken) async {
      await context.newRemoteAsset(id: id, ownerId: userId, checksum: 'sum $id', createdAt: taken);
      await (context.db.remoteAssetEntity.update()..where((row) => row.id.equals(id))).write(
        RemoteAssetEntityCompanion(name: Value(name)),
      );
    }

    /// As Free Up Space does it
    Future<void> free(String localId, String remoteId, String name, DateTime taken, {String? copyId}) async {
      await context.newLocalAsset(id: localId, name: name, checksum: 'sum $remoteId', createdAt: taken);
      final records = await freed.describe({localId: remoteId});
      await freed.add(records);
      await (context.db.localAssetEntity.delete()..where((row) => row.id.equals(localId))).go();
      if (copyId != null) {
        await freed.setCopy(localId, (id: copyId, size: 5));
      }
    }

    Future<Map<String, String?>> recorded(List<String> remoteIds) async => {
      for (final asset in await freed.get(remoteIds)) asset.remoteId: asset.copyId,
    };

    test('one whose original is nowhere any more is shown as a photo', () async {
      phone.files.addAll({
        '11': _file('A (Drime preview).jpg', first),
        '12': _file('B (Drime preview).jpg', first),
        '13': _file('C (Drime preview).jpg', first),
        '14': _file('D (Drime preview).jpg', first),
        '15': _file('E (Drime preview).jpg', first),
      });
      await free('1', 'r1', 'A.jpg', first, copyId: '11');
      await free('2', 'r2', 'B.jpg', first, copyId: '12');
      await free('3', 'r3', 'C.jpg', first, copyId: '13');
      // sent again under another number
      await context.newRemoteAsset(ownerId: userId, checksum: 'sum r2');
      // without a record, in Drime's trash
      await newDrimePhoto('r4', 'D.jpg', first);
      await (context.db.remoteAssetEntity.update()..where((row) => row.id.equals('r4'))).write(
        RemoteAssetEntityCompanion(deletedAt: Value(second)),
      );

      await sut.tidy();
      expect(await sut.showAlone(gone: {'r1', 'r2'}, knowsAll: false), isTrue);
      expect(phone.shown, {'11'});
      expect(await sut.showAlone(gone: {'r1', 'r2'}, knowsAll: true), isTrue);
      expect(phone.shown, {'11', '15'});
      expect(await sut.showAlone(gone: {'r1', 'r2'}, knowsAll: true), isFalse);
      expect(await recorded(['r4']), isEmpty);
    });

    test('two photos of the same name', () async {
      phone.files.addAll({
        '11': _file('IMG_1 (Drime preview).jpg', first),
        '12': _file('IMG_1 (Drime preview) (1).jpg', second),
      });
      await free('1', 'r1', 'IMG_1.jpg', first, copyId: '11');
      await free('2', 'r2', 'IMG_1.heic', second, copyId: '12');

      await sut.replaced(['r2']);

      expect(phone.files.keys, ['11']);
      expect(await recorded(['r1', 'r2']), {'r1': '11'});
    });

    test('of an earlier version: by name and date, once', () async {
      await newDrimePhoto('r1', 'IMG_1.jpg', first);
      await newDrimePhoto('r2', 'IMG_1 (1).jpg', second);
      phone.files.addAll({
        '11': _file('IMG_1 (Drime preview).jpg', first),
        '12': _file('IMG_1 (Drime preview) (1).jpg', second),
      });

      await sut.replaced(['r1']);

      expect(phone.files.keys, ['12']);
      expect(await recorded(['r1', 'r2']), {'r2': '12'});
    });

    test('of an earlier version: left alone when it is not clear', () async {
      await newDrimePhoto('r1', 'IMG_1.jpg', first);
      await newDrimePhoto('r2', 'IMG_1.heic', first.add(const Duration(seconds: 1)));
      phone.files['11'] = _file('IMG_1 (Drime preview).jpg', first);
      phone.files['12'] = _file('IMG_2 (Drime preview).jpg', first);

      await sut.replaced(['r1', 'r2']);

      expect(phone.files.keys, ['11', '12']);
      expect(await recorded(['r1', 'r2']), isEmpty);
    });

    test('one that was edited stays, one of another installation is tried again', () async {
      phone.files.addAll({
        '11': _file('A (Drime preview).jpg', first, state: SmallCopyState.edited),
        '12': _file('B (Drime preview).jpg', first, state: SmallCopyState.foreign),
      });
      await free('1', 'r1', 'A.jpg', first, copyId: '11');
      await free('2', 'r2', 'B.jpg', first, copyId: '12');

      await sut.replaced(['r1', 'r2']);

      expect(phone.files.keys, ['11', '12']);
      expect(await recorded(['r1', 'r2']), {'r2': '12'});
    });

    test('Hide and Delete find the one of their photo, and say when it is not clear', () async {
      await newDrimePhoto('r3', 'IMG_3.jpg', first);
      await newDrimePhoto('r4', 'IMG_3.heic', first);
      phone.files.addAll({
        '11': _file('IMG_1 (Drime preview).jpg', first),
        '12': _file('IMG_1 (Drime preview) (1).jpg', second),
        '13': _file('IMG_3 (Drime preview).jpg', first),
      });
      await free('1', 'r1', 'IMG_1.jpg', first, copyId: '11');
      await free('2', 'r2', 'IMG_1.heic', second, copyId: '12');

      final (:copies, :unclear) = await sut.look(['r2', 'r3']);
      expect(copies.single.asset.copyId, '12');
      expect(unclear, {'r3'});

      expect(await sut.remove([copies.single.asset], trash: true), isEmpty);
      expect(phone.files.keys, ['11', '13']);
      expect((await sut.look(['r2'])).copies, isEmpty);

      await sut.restore(['r2']);
      expect((await sut.look(['r2'])).copies.single.asset.copyId, '12');
    });

    test('takes the place of its photo in that folder, but never in the one of the small copies', () async {
      phone.folders.addAll({'1': 'Pictures/Trips', '2': 'DCIM/Fotos previews'});

      expect(await sut.folderOf('1'), 'Pictures/Trips');
      expect(await sut.folderOf('2'), isNull);
      expect(await sut.folderOf('gone'), isNull);
      expect(SmallCopies.folderNamed('Camera'), 'DCIM/Camera');
      for (final name in [null, '', 'Fotos previews', 'a/b', '.thumbnails']) {
        expect(SmallCopies.folderNamed(name), isNull, reason: '$name');
      }
    });

    test('goes too when the original came back on another way', () async {
      phone.files.addAll({'11': _file('A (Drime preview).jpg', first), '12': _file('B (Drime preview).jpg', first)});
      await free('1', 'r1', 'A.jpg', first, copyId: '11');
      await free('2', 'r2', 'B.jpg', first, copyId: '12');
      await context.newLocalAsset(id: '1', name: 'A.jpg', checksum: 'sum r1');

      await sut.tidy();

      expect(phone.files.keys, ['12']);
      expect(await recorded(['r1', 'r2']), {'r2': '12'});
    });
  });
}

({SmallCopyFile file, SmallCopyState state}) _file(
  String name,
  DateTime taken, {
  SmallCopyState state = SmallCopyState.own,
}) => (file: SmallCopyFile(id: '', name: name, size: 5, taken: taken.millisecondsSinceEpoch), state: state);

class _Phone extends Fake implements SmartApi {
  var shown = <String>{};

  @override
  Future<bool> showCopies(List<String> ids) async {
    final isNews = !setEquals(shown, ids.toSet());
    shown = ids.toSet();
    return isNews;
  }

  /// The folder of each photo by its ID
  final folders = <String, String>{};

  @override
  Future<String?> folderOf(String id) async => folders[id];

  final files = <String, ({SmallCopyFile file, SmallCopyState state})>{};
  final trashed = <String, ({SmallCopyFile file, SmallCopyState state})>{};

  @override
  Future<List<SmallCopyState>> copyStates(List<SmallCopyFile> copies) async => [
    for (final copy in copies) files[copy.id]?.state ?? SmallCopyState.gone,
  ];

  @override
  Future<List<String>> restoreCopies(List<String> ids) async {
    files.addAll({for (final id in ids) id: trashed.remove(id)!});
    return ids;
  }

  @override
  Future<List<SmallCopyFile>> smallCopies() async => [
    for (final MapEntry(key: id, value: (:file, state: _)) in files.entries)
      SmallCopyFile(id: id, name: file.name, size: file.size, taken: file.taken),
  ];

  @override
  Future<List<SmallCopyState>> removeCopies(List<SmallCopyFile> copies, bool trash) async => [
    for (final copy in copies)
      switch (files[copy.id]?.state) {
        null => SmallCopyState.gone,
        SmallCopyState.own => _take(copy.id, trash),
        final other => other,
      },
  ];

  SmallCopyState _take(String id, bool trash) {
    final file = files.remove(id)!;
    if (trash) {
      trashed[id] = file;
    }
    return SmallCopyState.removed;
  }
}
