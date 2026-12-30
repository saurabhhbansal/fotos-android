import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
import '../repository.mocks.dart';
import '../unit/factories/local_asset_factory.dart';

class _MockProof extends Mock implements DrimeProof {}

class _MockSmallCopies extends Mock implements SmallCopies {}

void main() {
  late CleanupService sut;

  late MockLocalAssetRepository localAssetRepository;
  late MockAssetMediaRepository assetMediaRepository;

  late _MockProof proof;
  late _MockSmallCopies smallCopies;
  late MockFreedAssetRepository freed;

  setUpAll(() {
    registerFallbackValue(LocalAssetFactory.create());
    registerFallbackValue((id: '', size: 0));
  });

  setUp(() {
    proof = _MockProof();
    localAssetRepository = MockLocalAssetRepository();
    assetMediaRepository = MockAssetMediaRepository();
    smallCopies = _MockSmallCopies();
    freed = MockFreedAssetRepository();
    sut = CleanupService(localAssetRepository, assetMediaRepository, proof, smallCopies, freed);
  });

  group('CleanupService.removeStoredInDrime', () {
    final file = (path: '/nowhere', size: 1, modified: DateTime(2026), changed: DateTime(2026));
    void answer(List<String> proven) => when(
      () => proof.proven(
        any(),
        uploaded: any(named: 'uploaded'),
        progress: any(named: 'progress'),
        isCancelled: any(named: 'isCancelled'),
      ),
    ).thenAnswer((_) async => {for (final id in proven) id: (remoteId: 'r$id', sha256: 's$id', file: file)});

    setUp(() {
      when(
        () => proof.stillTrue(any(), any()),
      ).thenAnswer((call) async => (call.positionalArguments.first as Iterable<String>).toList());
      when(
        () => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')),
      ).thenAnswer((invocation) async => (invocation.positionalArguments.first as List<String>).toList());
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});
      when(() => freed.describe(any())).thenAnswer(
        (call) async => [
          for (final MapEntry(:key, :value) in (call.positionalArguments.first as Map<String, String>).entries)
            FreedAsset(id: key, remoteId: value, checksum: 'c$key', name: '$key.jpg', takenAt: DateTime(2026)),
        ],
      );
      when(() => freed.add(any())).thenAnswer((_) async {});
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => const {});
      when(() => freed.setCopy(any(), any())).thenAnswer((_) async {});
    });

    test('removes only what Drime confirmed', () async {
      answer(['a', 'c']);

      expect(await sut.removeStoredInDrime(['a', 'b', 'c'], trash: false), (deleted: 2, kept: 1));
      verify(() => assetMediaRepository.deleteAll(['a', 'c'], trash: false)).called(1);
      verifyNoMoreInteractions(assetMediaRepository);
    });

    test('a small copy takes the place of what went, and only of that', () async {
      answer(['a', 'b']);
      SmallCopy copy(String id) =>
          (file: File('/nowhere/$id'), name: SmallCopies.nameOf('$id.HEIC'), taken: DateTime(2026));
      final assets = {
        for (final id in ['a', 'b']) id: LocalAssetFactory.create(id: id),
      };
      final files = {
        for (final id in ['a', 'b']) id: copy(id),
      };
      for (final id in ['a', 'b']) {
        when(() => localAssetRepository.getById(id)).thenAnswer((_) async => assets[id]);
        when(() => smallCopies.make(assets[id]!)).thenAnswer((_) async => files[id]);
        when(() => smallCopies.keep(files[id]!)).thenAnswer((_) async => (id: 'copy of $id', size: 7));
        when(() => smallCopies.discard(files[id]!)).thenAnswer((_) async {});
      }
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((_) async => ['a']);

      expect(await sut.removeStoredInDrime(['a', 'b'], smallCopies: true), (deleted: 1, kept: 0));
      verifyInOrder([
        () => smallCopies.make(assets['b']!),
        () => freed.describe({'a': 'ra', 'b': 'rb'}),
        () => assetMediaRepository.deleteAll(['a', 'b'], trash: true),
        () => freed.add(any(that: predicate<Iterable<FreedAsset>>((added) => added.single.remoteId == 'ra'))),
        () => localAssetRepository.deleteAssets(['a']),
        () => smallCopies.keep(files['a']!),
        () => freed.setCopy('a', (id: 'copy of a', size: 7)),
        () => smallCopies.discard(files['b']!),
      ]);
      expect(files['a']!.name, 'a (Drime preview).jpg');
    });

    test('a photo without its small copy stays, a video goes', () async {
      answer(['made', 'unreadable', 'broken', 'gone', 'video']);
      final assets = {
        for (final id in ['made', 'unreadable', 'broken']) id: LocalAssetFactory.create(id: id),
        'video': LocalAssetFactory.create(id: 'video').copyWith(type: AssetType.video),
      };
      final copy = (file: File('/nowhere/made'), name: 'made.jpg', taken: DateTime(2026));
      when(
        () => localAssetRepository.getById(any()),
      ).thenAnswer((invocation) async => assets[invocation.positionalArguments.first]);
      when(() => smallCopies.make(assets['made']!)).thenAnswer((_) async => copy);
      when(() => smallCopies.make(assets['unreadable']!)).thenAnswer((_) async => null);
      when(() => smallCopies.make(assets['broken']!)).thenThrow(Exception('no room'));
      when(() => smallCopies.make(assets['video']!)).thenAnswer((_) async => null);
      when(() => smallCopies.keep(copy)).thenAnswer((_) async => null);

      expect(
        await sut.removeStoredInDrime(['made', 'unreadable', 'broken', 'gone', 'video', 'unproven'], smallCopies: true),
        (deleted: 2, kept: 4),
      );
      verify(() => assetMediaRepository.deleteAll(['made', 'video'], trash: true)).called(1);
      verifyNoMoreInteractions(assetMediaRepository);
    });

    test('a photo that was edited meanwhile stays, and its small copy goes', () async {
      answer(['a', 'b']);
      final copies = <String, SmallCopy>{};
      for (final id in ['a', 'b']) {
        final asset = LocalAssetFactory.create(id: id);
        final copy = copies[id] = (file: File('/nowhere/$id'), name: '$id.jpg', taken: DateTime(2026));
        when(() => localAssetRepository.getById(id)).thenAnswer((_) async => asset);
        when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
        when(() => smallCopies.keep(copy)).thenAnswer((_) async => null);
        when(() => smallCopies.discard(copy)).thenAnswer((_) async {});
      }
      when(() => proof.stillTrue(any(), any())).thenAnswer((_) async => ['a']);

      expect(await sut.removeStoredInDrime(['a', 'b'], smallCopies: true), (deleted: 1, kept: 1));
      verify(() => assetMediaRepository.deleteAll(['a'], trash: true)).called(1);
      verify(() => smallCopies.discard(copies['b']!)).called(1);
      verifyNever(() => smallCopies.keep(copies['b']!));

      expect(await sut.removeStoredInDrime(['a', 'b']), (deleted: 1, kept: 1));
    });

    test('Drime out of reach right before the removal: nothing goes, and the person is told', () async {
      answer(['a']);
      final asset = LocalAssetFactory.create(id: 'a');
      final copy = (file: File('/nowhere/a'), name: 'a.jpg', taken: DateTime(2026));
      when(() => localAssetRepository.getById('a')).thenAnswer((_) async => asset);
      when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
      when(() => smallCopies.discard(copy)).thenAnswer((_) async {});
      when(
        () => proof.stillTrue(any(), any()),
      ).thenThrow(const DrimeException(502, 'The connection to Drime was lost.'));

      for (final withCopies in [true, false]) {
        await expectLater(
          sut.removeStoredInDrime(['a'], smallCopies: withCopies),
          throwsA(isA<DrimeException>().having((error) => error.message, 'message', contains('Nothing was removed'))),
        );
      }
      verify(() => smallCopies.discard(copy)).called(1);
      verifyZeroInteractions(assetMediaRepository);
    });

    test('Drime out of reach after the first part: the rest stays', () async {
      final ids = [for (var i = 0; i < 501; i++) 'video ${'$i'.padLeft(3, '0')}'];
      answer(ids);
      when(() => localAssetRepository.getById(any())).thenAnswer(
        (call) async => LocalAssetFactory.create(
          id: call.positionalArguments.first as String,
        ).copyWith(type: AssetType.video, createdAt: DateTime(2026)),
      );
      when(() => smallCopies.make(any())).thenAnswer((_) async => null);
      var asked = 0;
      when(() => proof.stillTrue(any(), any())).thenAnswer((call) async {
        if (++asked > 1) {
          throw const DrimeException(502, 'The connection to Drime was lost.');
        }
        return (call.positionalArguments.first as Iterable<String>).toList();
      });

      expect(await sut.removeStoredInDrime(ids, smallCopies: true), (deleted: 500, kept: 1));
      verify(() => assetMediaRepository.deleteAll(ids.take(500).toList(), trash: true)).called(1);
      verifyNoMoreInteractions(assetMediaRepository);
    });

    test('a photo that was hidden meanwhile gets no small copy', () async {
      answer(['before', 'while asked', 'open']);
      final copies = <String, SmallCopy>{};
      for (final id in ['before', 'while asked', 'open']) {
        final asset = LocalAssetFactory.create(id: id);
        final copy = copies[id] = (file: File('/nowhere/$id'), name: '$id.jpg', taken: DateTime(2026));
        when(() => localAssetRepository.getById(id)).thenAnswer((_) async => asset);
        when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
        when(() => smallCopies.keep(copy)).thenAnswer((_) async => null);
        when(() => smallCopies.discard(copy)).thenAnswer((_) async {});
      }
      var hidden = {'before'};
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => hidden);
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((call) async {
        hidden = {'before', 'while asked'};
        return (call.positionalArguments.first as List<String>).toList();
      });

      expect(await sut.removeStoredInDrime(copies.keys.toList(), smallCopies: true), (deleted: 2, kept: 1));
      verify(() => assetMediaRepository.deleteAll(any(that: isNot(contains('before'))), trash: true)).called(1);
      verify(() => smallCopies.discard(copies['before']!)).called(1);
      verify(() => smallCopies.discard(copies['while asked']!)).called(1);
      verify(() => smallCopies.keep(copies['open']!)).called(1);
      verifyNever(() => smallCopies.keep(copies['while asked']!));
    });

    test('a hidden photo leaves the way Hide takes it, and no other', () async {
      answer(['a']);
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => {'a'});

      expect(await sut.removeStoredInDrime(['a']), (deleted: 0, kept: 1));
      verifyZeroInteractions(assetMediaRepository);

      expect(await sut.removeStoredInDrime(['a'], trash: false), (deleted: 1, kept: 0));
      verify(() => assetMediaRepository.deleteAll(['a'], trash: false)).called(1);
    });

    test('stopping while the small copies are made removes nothing', () async {
      answer(['a', 'b']);
      final asset = LocalAssetFactory.create(id: 'a');
      final copy = (file: File('/nowhere/a'), name: 'a.jpg', taken: DateTime(2026));
      var isStopped = false;
      when(() => localAssetRepository.getById('a')).thenAnswer((_) async => asset);
      when(() => localAssetRepository.getById('b')).thenAnswer((_) async => LocalAssetFactory.create(id: 'b'));
      when(() => smallCopies.make(asset)).thenAnswer((_) async {
        isStopped = true;
        return copy;
      });
      when(() => smallCopies.discard(copy)).thenAnswer((_) async {});

      expect(await sut.removeStoredInDrime(['a', 'b'], smallCopies: true, isCancelled: () => isStopped), (
        deleted: 0,
        kept: 0,
      ));
      verify(() => smallCopies.make(any())).called(1);
      verify(() => smallCopies.discard(copy)).called(1);
      verifyZeroInteractions(assetMediaRepository);
    });

    test('nobody is asked when no small copy could be made', () async {
      answer(['a']);
      final asset = LocalAssetFactory.create(id: 'a');
      when(() => localAssetRepository.getById('a')).thenAnswer((_) async => asset);
      when(() => smallCopies.make(asset)).thenAnswer((_) async => null);

      expect(await sut.removeStoredInDrime(['a'], smallCopies: true), (deleted: 0, kept: 1));
      verifyZeroInteractions(assetMediaRepository);
    });

    test('removes nothing when nothing is confirmed', () async {
      answer(const []);

      expect(await sut.removeStoredInDrime(['a']), (deleted: 0, kept: 1));
      verifyZeroInteractions(assetMediaRepository);
    });

    test('removes nothing when it is stopped', () async {
      answer(['a']);

      expect(await sut.removeStoredInDrime(['a'], isCancelled: () => true), (deleted: 0, kept: 0));
      verifyZeroInteractions(assetMediaRepository);
    });
  });

  group('small copies of photos that left the phone before', () {
    HeldCopy copy(String id, SmallCopyState state) => (
      asset: FreedAsset(
        id: id,
        remoteId: 'r$id',
        checksum: 'c$id',
        name: 'IMG_1.jpg',
        takenAt: DateTime(2026),
        copyId: 'copy $id',
      ),
      state: state,
    );
    final own = copy('own', .own);
    final edited = copy('edited', .edited);
    final foreign = copy('foreign', .foreign);
    final lost = copy('lost', .own);
    final all = ['rown', 'redited', 'rforeign', 'rlost', 'runclear', 'rnone'];

    setUp(() {
      registerFallbackValue(const <FreedAsset>[]);
      when(
        () => smallCopies.look(any()),
      ).thenAnswer((_) async => (copies: [own, edited, foreign, lost], unclear: {'runclear'}));
      when(() => smallCopies.remove(any(), trash: any(named: 'trash'))).thenAnswer(
        (call) async => [
          for (final asset in call.positionalArguments.first as List<FreedAsset>)
            if (asset.id != 'own' && asset.id != 'lost') asset,
        ],
      );
      when(() => freed.forgetCopies(any())).thenAnswer((_) async {});
      when(() => proof.held(any())).thenAnswer((_) async => {'rown', 'redited', 'rforeign'});
    });

    test('Hide removes them for good, once Drime was asked for the originals', () async {
      when(
        () => assetMediaRepository.deleteAll(['copy foreign'], trash: false),
      ).thenAnswer((_) async => ['copy foreign']);

      expect(await sut.hideSmallCopies(all), {'redited', 'rlost', 'runclear'});
      verify(
        () => proof.held({'rown': 'cown', 'redited': 'cedited', 'rforeign': 'cforeign', 'rlost': 'clost'}),
      ).called(1);
      verify(() => smallCopies.remove([own.asset, edited.asset])).called(1);
      verify(() => freed.forgetCopies(['copy foreign'])).called(1);
    });

    test('Hide leaves them when Drime can not be asked', () async {
      when(() => proof.held(any())).thenThrow(const DrimeException(502, 'No connection.'));

      expect(await sut.hideSmallCopies(all), {'rown', 'redited', 'rforeign', 'rlost', 'runclear'});
      verifyNever(() => smallCopies.remove(any(), trash: any(named: 'trash')));
      verifyZeroInteractions(assetMediaRepository);
    });

    test('Delete puts them into the trash of the phone', () async {
      expect(await sut.foreignSmallCopies(all), ['copy foreign']);
      expect(await sut.trashSmallCopies(all), {'redited', 'rforeign', 'runclear'});
      verify(() => smallCopies.remove([own.asset, edited.asset, foreign.asset, lost.asset], trash: true)).called(1);
    });
  });

  group('CleanupService.deleteLocalAssets', () {
    test('returns 0 and does nothing for empty input', () async {
      final result = await sut.deleteLocalAssets([]);

      expect(result, 0);
      verifyNever(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')));
      verifyNever(() => localAssetRepository.deleteAssets(any()));
    });

    test('deletes in a single batch when under limit', () async {
      final ids = List.generate(999, (i) => 'asset-$i');

      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((invocation) async {
        return (invocation.positionalArguments.first as List<String>).toList();
      });
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});

      final result = await sut.deleteLocalAssets(ids);

      expect(result, ids.length);
      verify(() => assetMediaRepository.deleteAll(ids)).called(1);
      verify(() => localAssetRepository.deleteAssets(ids)).called(1);
    });

    test('deletes in platform-specific batches when over limit', () async {
      final batchSize = CurrentPlatform.isAndroid ? 2000 : 10000;
      final ids = List.generate(batchSize * 2 + 501, (i) => 'asset-$i');
      final capturedBatches = <List<String>>[];

      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((invocation) async {
        final batch = (invocation.positionalArguments.first as List<String>).toList();
        capturedBatches.add(batch);
        return batch;
      });
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});

      final result = await sut.deleteLocalAssets(ids);

      expect(result, ids.length);
      expect(capturedBatches.length, 3);
      expect(capturedBatches[0].length, batchSize);
      expect(capturedBatches[1].length, batchSize);
      expect(capturedBatches[2].length, 501);
      expect(capturedBatches[0].first, 'asset-0');
      expect(capturedBatches[0].last, 'asset-${batchSize - 1}');
      expect(capturedBatches[1].first, 'asset-$batchSize');
      expect(capturedBatches[1].last, 'asset-${batchSize * 2 - 1}');
      expect(capturedBatches[2].first, 'asset-${batchSize * 2}');
      expect(capturedBatches[2].last, 'asset-${batchSize * 2 + 500}');
      verify(() => localAssetRepository.deleteAssets(any())).called(3);
    });
  });
}
