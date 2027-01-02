import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
import '../unit/factories/local_asset_factory.dart';

class _MockService extends Mock implements DrimeService {}

void main() {
  late MockLocalAssetRepository localAssets;
  late MockStorageRepository storage;
  late _MockService service;
  late DrimeProof sut;
  late Set<String> exact;

  setUp(() {
    localAssets = MockLocalAssetRepository();
    storage = MockStorageRepository();
    DrimeService.instance = service = _MockService();
    sut = DrimeProof(localAssets, storage);
    exact = {};
    when(() => localAssets.getFavorites(any())).thenAnswer((_) async => const {});
    when(() => storage.getFileForAsset(any())).thenAnswer((call) async => File('/${call.positionalArguments.first}'));
    when(() => service.prove(any(), readBack: any(named: 'readBack'))).thenAnswer(
      (call) => Stream.fromIterable([
        for (final MapEntry(:key, :value)
            in (call.positionalArguments.first as Map<String, String>).entries.toList().reversed)
          (id: key, sha256: exact.contains(value) ? 'sha of $value' : null),
      ]),
    );
  });

  void inDrime(Map<String, String> ids) => when(() => localAssets.getRemoteIds(any())).thenAnswer((_) async => ids);

  test('only what Drime confirms, each file for itself', () async {
    inDrime({'a': 'x', 'b': 'x', 'c': 'y'});
    exact = {'/a', '/c'};
    final progress = <int>[];

    final proven = await sut.proven(['a', 'b', 'c', 'd'], progress: (done, _) => progress.add(done));

    expect(proven.keys, ['a', 'c']);
    expect(progress, [1, 2, 3, 4]);
  });

  test('what was just backed up counts too, but only if asked for', () async {
    inDrime({});
    exact = {'/a', '/b'};

    expect(await sut.proven(['a'], uploaded: {'a': 'x', 'b': 'y'}).then((p) => p.keys), ['a']);
  });

  test('a file that is gone from the phone is not confirmed', () async {
    inDrime({'a': 'x'});
    exact = {'/a'};
    when(() => storage.getFileForAsset('a')).thenAnswer((_) async => null);

    expect(await sut.proven(['a']), isEmpty);
  });

  test('stopping confirms nothing', () async {
    inDrime({'a': 'x', 'b': 'y'});
    exact = {'/a', '/b'};

    expect(await sut.proven(['a', 'b'], isCancelled: () => true), isEmpty);
  });

  test('what was edited or removed after the comparison stays', () async {
    final dir = await Directory.systemTemp.createTemp('proof');
    addTearDown(() => dir.delete(recursive: true));
    final ids = ['same', 'edited', 'dated back', 'removed'];
    for (final id in ids) {
      File('${dir.path}/$id').writeAsStringSync('photo');
    }
    when(
      () => storage.getFileForAsset(any()),
    ).thenAnswer((call) async => File('${dir.path}/${call.positionalArguments.first}'));
    inDrime({for (final id in ids) id: 'r$id'});
    exact = {for (final id in ids) '${dir.path}/$id'};
    final proven = await sut.proven(ids);
    expect(await sut.unchanged(ids, proven), ids);

    await Future<void>.delayed(const Duration(milliseconds: 1100));
    File('${dir.path}/edited').writeAsStringSync('photo, edited');
    // the same size and the old date, as some editors leave it
    final modified = File('${dir.path}/dated back').lastModifiedSync();
    File('${dir.path}/dated back')
      ..writeAsStringSync('other')
      ..setLastModifiedSync(modified);
    File('${dir.path}/removed').deleteSync();

    expect(await sut.unchanged([...ids, 'never compared'], proven), ['same']);
  });

  test('right before the removal Drime is asked again, and the file looked at', () async {
    final dir = await Directory.systemTemp.createTemp('proof');
    addTearDown(() => dir.delete(recursive: true));
    final ids = ['same', 'trashed meanwhile', 'edited'];
    for (final id in ids) {
      File('${dir.path}/$id').writeAsStringSync('photo');
    }
    when(
      () => storage.getFileForAsset(any()),
    ).thenAnswer((call) async => File('${dir.path}/${call.positionalArguments.first}'));
    inDrime({for (final id in ids) id: 'r$id'});
    exact = {for (final id in ids) '${dir.path}/$id'};
    final proven = await sut.proven(ids);
    File('${dir.path}/edited').writeAsStringSync('photo, edited');
    when(() => service.stillHolds(any())).thenAnswer((_) async => {'rsame', 'redited'});

    expect(await sut.stillTrue([...ids, 'never compared'], proven), ['same']);
    verify(() => service.stillHolds({for (final id in ids) 'r$id': 'sha of ${dir.path}/$id'})).called(1);

    when(() => service.stillHolds(any())).thenThrow(const DrimeException(502, 'The connection to Drime was lost.'));
    await expectLater(sut.stillTrue(ids, proven), throwsA(isA<DrimeException>()));
  });

  test('more than one part', () async {
    final ids = [for (var i = 0; i < 250; i++) '$i'];
    inDrime({for (final id in ids) id: 'r$id'});
    exact = {for (final id in ids) '/$id'};

    expect((await sut.proven(ids)).keys, ids);
    verify(() => service.prove(any(), readBack: any(named: 'readBack'))).called(3);
  });

  test('a favorite stays until Drime knows that it is one', () async {
    inDrime({'a': 'x', 'b': 'y'});
    exact = {'/a', '/b'};
    final heart = LocalAssetFactory.create().copyWith(id: 'a', checksum: 'sum', isFavorite: true);
    when(() => localAssets.getFavorites(any())).thenAnswer((_) async => const {'a'});
    when(
      () => localAssets.getForHearts(
        ids: any(named: 'ids'),
        checksums: any(named: 'checksums'),
      ),
    ).thenAnswer((_) async => [heart]);
    when(service.wantedHearts).thenAnswer((_) async => (ids: const <String>[], checksums: const <String>[]));
    when(() => service.tellHearts(any())).thenAnswer((_) async => const {});

    when(service.hasUnsent).thenAnswer((_) async => true);
    when(() => localAssets.getRemoteIds(any())).thenAnswer(
      (call) async => {for (final id in call.positionalArguments.first as Iterable<String>) id: id == 'a' ? 'x' : 'y'},
    );
    expect((await sut.proven(['a', 'b'])).keys, ['b']);
    verify(() => service.tellHearts([(id: 'a', checksum: 'sum', isFavorite: true)])).called(1);

    when(service.hasUnsent).thenThrow(const DrimeException(0, 'No connection.'));
    expect((await sut.proven(['a', 'b'])).keys, ['b']);

    when(service.hasUnsent).thenAnswer((_) async => false);
    expect((await sut.proven(['a', 'b'])).keys, ['a', 'b']);
  });
}
