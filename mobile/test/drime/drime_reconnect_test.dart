import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:mocktail/mocktail.dart';

class _Worker extends Mock implements BackgroundWorkerFgService {}

class _Drime extends DrimeService {
  static bool? needsReconnect;

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<Map<String, dynamic>> call(String path, [Map<String, Object?> body = const {}]) async =>
      needsReconnect == null ? throw StateError('no answer') : {'needsReconnect': needsReconnect};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Worker worker;
  late ProviderContainer container;

  setUp(() {
    DrimeService.instance = _Drime();
    worker = _Worker();
    when(worker.enable).thenAnswer((_) async {});
    when(worker.disable).thenAnswer((_) async {});
    container = ProviderContainer(overrides: [backgroundWorkerFgServiceProvider.overrideWithValue(worker)]);
  });

  tearDown(() => container.dispose());

  test('there is work in the background only while Drime accepts the sign-in', () async {
    final reconnect = container.read(reconnectProvider.notifier);
    _Drime.needsReconnect = false;
    await reconnect.refresh();
    await reconnect.refresh();
    expect(container.read(reconnectProvider), isFalse);
    verify(worker.enable).called(1);

    _Drime.needsReconnect = true;
    await reconnect.refresh();
    await reconnect.refresh();
    expect(container.read(reconnectProvider), isTrue);
    verify(worker.disable).called(1);

    // no answer says nothing about the sign-in
    _Drime.needsReconnect = null;
    await reconnect.refresh();
    expect(container.read(reconnectProvider), isTrue);
    verifyNever(worker.enable);

    _Drime.needsReconnect = false;
    await reconnect.refresh();
    expect(container.read(reconnectProvider), isFalse);
    verify(worker.enable).called(1);
  });

  test('without an answer at the start the work is planned as always', () async {
    _Drime.needsReconnect = null;
    await container.read(reconnectProvider.notifier).refresh();
    verify(worker.enable).called(1);
    expect(container.read(reconnectProvider), isFalse);
  });
}
