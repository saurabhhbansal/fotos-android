import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_hearts.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
import '../service.mocks.dart';
import '../unit/factories/local_asset_factory.dart';

class _MockService extends Mock implements DrimeService {}

void main() {
  late MockLocalAssetRepository localAssets;
  late MockNativeSyncApi native;
  late _MockService service;
  late PhoneHearts sut;

  LocalAsset asset(String id, {AssetType type = AssetType.image, bool isFavorite = false}) =>
      LocalAssetFactory.create().copyWith(id: id, checksum: 'sum-$id', type: type, isFavorite: isFavorite);

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized().handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    localAssets = MockLocalAssetRepository();
    native = MockNativeSyncApi();
    DrimeService.instance = service = _MockService();
    sut = PhoneHearts(localAssets, native);
    when(service.wantedHearts).thenAnswer((_) async => (ids: ['1'], checksums: ['sum-2']));
    when(
      () => localAssets.getForHearts(ids: ['1'], checksums: ['sum-2']),
    ).thenAnswer((_) async => [asset('1', isFavorite: true), asset('2'), asset('3', type: AssetType.video)]);
    when(() => service.tellHearts(any())).thenAnswer((_) async => {'1': false, '2': true, '3': true});
    when(() => service.wroteHearts(any())).thenAnswer((_) async {});
    when(() => native.setFavorites(any(), any(), any())).thenAnswer((_) async => true);
  });

  test('what was set in the app goes into the gallery', () async {
    await sut.look();
    verify(
      () => service.tellHearts([
        (id: '1', checksum: 'sum-1', isFavorite: true),
        (id: '2', checksum: 'sum-2', isFavorite: false),
        (id: '3', checksum: 'sum-3', isFavorite: false),
      ]),
    ).called(1);
    verifyInOrder([
      () => native.setFavorites(['2'], ['3'], true),
      () => service.wroteHearts({'2': true, '3': true}),
      () => native.setFavorites(['1'], [], false),
      () => service.wroteHearts({'1': false}),
    ]);
  });

  test('an older Android, or a failure, is no reason to fail', () async {
    when(() => native.setFavorites(any(), any(), any())).thenAnswer((_) async => false);
    await sut.look();
    verifyNever(() => service.wroteHearts(any()));
    when(service.wantedHearts).thenThrow(StateError('closed'));
    await sut.look();
  });

  test('nothing is written while the app is not open', () async {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await sut.look();
    verify(() => service.tellHearts(any())).called(1);
    verifyNever(() => native.setFavorites(any(), any(), any()));
  });

  test('a photo that is not backed up gets its heart in the gallery and at once in the app', () async {
    when(() => localAssets.setFavorite(any(), isFavorite: any(named: 'isFavorite'))).thenAnswer((_) async {});
    final photos = [asset('1'), asset('3', type: AssetType.video)];
    expect(await sut.set(photos, isFavorite: true), photos);
    verifyInOrder([
      () => native.setFavorites(['1'], ['3'], true),
      () => localAssets.setFavorite(['1', '3'], isFavorite: true),
    ]);
    when(() => native.setFavorites(any(), any(), any())).thenAnswer((_) async => false);
    expect(await sut.set(photos, isFavorite: true), isEmpty);
  });
}
