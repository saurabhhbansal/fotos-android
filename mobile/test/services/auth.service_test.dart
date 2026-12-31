import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/network_api.g.dart';
import 'package:immich_mobile/platform/remote_image_api.g.dart';
import 'package:immich_mobile/services/auth.service.dart';
import 'package:immich_mobile/services/view_intent.service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:openapi/api.dart';

import '../repository.mocks.dart';
import '../service.mocks.dart';

class MockViewIntentService extends Mock implements ViewIntentService {}

void main() {
  late AuthService sut;
  late MockAuthApiRepository authApiRepository;
  late MockAuthRepository authRepository;
  late MockApiService apiService;
  late MockBackgroundSyncManager backgroundSyncManager;
  late Drift db;

  setUp(() async {
    authApiRepository = MockAuthApiRepository();
    authRepository = MockAuthRepository();
    apiService = MockApiService();
    backgroundSyncManager = MockBackgroundSyncManager();
    final shortcuts = MockViewIntentService();
    when(() => shortcuts.setShortcuts(any())).thenAnswer((_) => Future.value());
    final worker = MockBackgroundWorkerFgService();
    when(worker.disable).thenAnswer((_) async {});
    sut = AuthService(authApiRepository, authRepository, apiService, backgroundSyncManager, shortcuts, worker);

    registerFallbackValue(Uri());
  });

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db));
    await SettingsRepository.ensureInitialized(db);
  });

  tearDownAll(() async {
    await db.close();
  });

  test('signing out leaves none of the pictures behind', () async {
    final asked = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final (name, reply) in [('RemoteImageApi.clearCache', 1), ('NetworkApi.clearCookies', null)]) {
      final channel = BasicMessageChannel<Object?>(
        'dev.flutter.pigeon.immich_mobile.$name',
        RemoteImageApi.pigeonChannelCodec,
      );
      messenger.setMockDecodedMessageHandler(channel, (_) async {
        asked.add(name);
        return [reply];
      });
      addTearDown(() => messenger.setMockDecodedMessageHandler(channel, null));
    }
    when(() => backgroundSyncManager.cancel()).thenAnswer((_) async {});
    when(() => authRepository.clearLocalData()).thenAnswer((_) async {});

    await sut.clearLocalData();

    expect(asked, unorderedEquals(['RemoteImageApi.clearCache', 'NetworkApi.clearCookies']));
  });

  group('validateServerUrl', () {
    test('Should resolve HTTP endpoint', () async {
      const testUrl = 'http://ip:2283';
      const resolvedUrl = 'http://ip:2283/api';

      when(() => apiService.resolveAndSetEndpoint(testUrl)).thenAnswer((_) async => resolvedUrl);
      when(() => apiService.setDeviceInfoHeader()).thenAnswer((_) async => {});

      final result = await sut.validateServerUrl(testUrl);

      expect(result, resolvedUrl);

      verify(() => apiService.resolveAndSetEndpoint(testUrl)).called(1);
      verify(() => apiService.setDeviceInfoHeader()).called(1);
    });

    test('Should resolve HTTPS endpoint', () async {
      const testUrl = 'https://immich.domain.com';
      const resolvedUrl = 'https://immich.domain.com/api';

      when(() => apiService.resolveAndSetEndpoint(testUrl)).thenAnswer((_) async => resolvedUrl);
      when(() => apiService.setDeviceInfoHeader()).thenAnswer((_) async => {});

      final result = await sut.validateServerUrl(testUrl);

      expect(result, resolvedUrl);

      verify(() => apiService.resolveAndSetEndpoint(testUrl)).called(1);
      verify(() => apiService.setDeviceInfoHeader()).called(1);
    });

    test('Should throw error on invalid URL', () async {
      const testUrl = 'invalid-url';

      when(() => apiService.resolveAndSetEndpoint(testUrl)).thenThrow(Exception('Invalid URL'));

      expect(() async => await sut.validateServerUrl(testUrl), throwsA(isA<Exception>()));

      verify(() => apiService.resolveAndSetEndpoint(testUrl)).called(1);
      verifyNever(() => apiService.setDeviceInfoHeader());
    });

    test('Should throw error on unreachable server', () async {
      const testUrl = 'https://unreachable.server';

      when(() => apiService.resolveAndSetEndpoint(testUrl)).thenThrow(Exception('Server is not reachable'));

      expect(() async => await sut.validateServerUrl(testUrl), throwsA(isA<Exception>()));

      verify(() => apiService.resolveAndSetEndpoint(testUrl)).called(1);
      verifyNever(() => apiService.setDeviceInfoHeader());
    });
  });

  group('logout', () {
    test('Should clear native cookies after the server logout fails', () async {
      final calls = <String>[];
      when(() => authApiRepository.logout()).thenAnswer((_) async {
        calls.add('logout');
        throw ApiException(503, 'Server is not reachable');
      });
      when(() => backgroundSyncManager.cancel()).thenAnswer((_) async {});
      when(() => authRepository.clearLocalData()).thenAnswer((_) async {});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockDecodedMessageHandler(
        const BasicMessageChannel<Object?>(
          'dev.flutter.pigeon.immich_mobile.NetworkApi.clearCookies',
          NetworkApi.pigeonChannelCodec,
        ),
        (_) async {
          calls.add('clearCookies');
          return <Object?>[null];
        },
      );

      await sut.logout();

      expect(calls, ['logout', 'clearCookies']);
    });
  });
}
