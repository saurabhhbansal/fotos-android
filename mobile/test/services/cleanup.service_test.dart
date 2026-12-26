import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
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

  setUp(() {
    proof = _MockProof();
    localAssetRepository = MockLocalAssetRepository();
    assetMediaRepository = MockAssetMediaRepository();
    smallCopies = _MockSmallCopies();
    sut = CleanupService(localAssetRepository, assetMediaRepository, proof, smallCopies);
  });

  group('CleanupService.removeStoredInDrime', () {
    void answer(List<String> proven) => when(
      () => proof.proven(
        any(),
        uploaded: any(named: 'uploaded'),
        progress: any(named: 'progress'),
        isCancelled: any(named: 'isCancelled'),
      ),
    ).thenAnswer((_) async => proven);

    setUp(() {
      when(
        () => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')),
      ).thenAnswer((invocation) async => (invocation.positionalArguments.first as List<String>).toList());
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});
    });

    test('removes only what Drime confirmed', () async {
      answer(['a', 'c']);

      expect(await sut.removeStoredInDrime(['a', 'b', 'c'], trash: false), (deleted: 2, kept: 1));
      verify(() => assetMediaRepository.deleteAll(['a', 'c'], trash: false)).called(1);
      verifyNoMoreInteractions(assetMediaRepository);
    });

    test('a small copy takes the place of what went, and only of that', () async {
      answer(['a', 'b']);
      SmallCopy copy(String id) => (file: File('/nowhere/$id'), name: SmallCopies.nameOf('$id.HEIC'), taken: DateTime(2026));
      final assets = {for (final id in ['a', 'b']) id: LocalAssetFactory.create(id: id)};
      final files = {for (final id in ['a', 'b']) id: copy(id)};
      for (final id in ['a', 'b']) {
        when(() => localAssetRepository.getById(id)).thenAnswer((_) async => assets[id]);
        when(() => smallCopies.make(assets[id]!)).thenAnswer((_) async => files[id]);
        when(() => smallCopies.keep(files[id]!)).thenAnswer((_) async {});
        when(() => smallCopies.discard(files[id]!)).thenAnswer((_) async {});
      }
      when(
        () => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')),
      ).thenAnswer((_) async => ['a']);

      expect(await sut.removeStoredInDrime(['a', 'b'], smallCopies: true), (deleted: 1, kept: 0));
      verifyInOrder([
        () => smallCopies.make(assets['b']!),
        () => assetMediaRepository.deleteAll(['a', 'b'], trash: true),
        () => smallCopies.keep(files['a']!),
        () => smallCopies.discard(files['b']!),
      ]);
      expect(files['a']!.name, 'a (Drime preview).jpg');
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
