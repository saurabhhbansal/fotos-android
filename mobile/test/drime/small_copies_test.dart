import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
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
    final days = {'newest': 9, 'old': 2, 'twin b': 5, 'twin a': 5, 'oldest': 1};

    when(
      () => proof.proven(
        any(),
        uploaded: any(named: 'uploaded'),
        progress: any(named: 'progress'),
        isCancelled: any(named: 'isCancelled'),
      ),
    ).thenAnswer((_) async {
      final file = (path: '/nowhere', size: 1, modified: DateTime(2026), changed: DateTime(2026));
      return {for (final id in days.keys) id: file};
    });
    when(
      () => proof.unchanged(any(), any()),
    ).thenAnswer((call) async => (call.positionalArguments.first as Iterable<String>).toList());
    when(
      () => media.deleteAll(any(), trash: any(named: 'trash')),
    ).thenAnswer((invocation) async => (invocation.positionalArguments.first as List<String>).toList());
    when(() => repository.deleteAssets(any())).thenAnswer((_) async {});

    final kept = <String>[];
    for (final MapEntry(key: id, value: day) in days.entries) {
      final taken = DateTime(2026, 1, day);
      final asset = LocalAssetFactory.create(id: id).copyWith(createdAt: taken);
      final SmallCopy copy = (file: File('/nowhere/$id'), name: id, taken: taken);
      when(() => repository.getById(id)).thenAnswer((_) async => asset);
      when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
      when(() => smallCopies.keep(copy)).thenAnswer((_) async => kept.add(id));
    }

    final result = await CleanupService(
      repository,
      media,
      proof,
      smallCopies,
    ).removeStoredInDrime(days.keys.toList(), smallCopies: true);

    expect(result, (deleted: 5, kept: 0));
    expect(kept, ['oldest', 'old', 'twin a', 'twin b', 'newest']);
  });
}
