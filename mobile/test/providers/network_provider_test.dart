import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/backup/phone_watch.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/network.provider.dart';

class _Connectivity extends Fake implements ConnectivityApi {
  var network = [NetworkCapability.wifi];

  @override
  Future<List<NetworkCapability>> getCapabilities() async => network;
}

class _Watch extends Fake implements PhoneWatch {
  final told = StreamController<PhoneChange>.broadcast(sync: true);

  @override
  Stream<PhoneChange> get changes => told.stream;

  Future<void> close() => told.close();
}

void main() {
  test('follows the network as Android tells it', () async {
    final connectivity = _Connectivity();
    final watch = _Watch();
    addTearDown(watch.close);
    final container = ProviderContainer(
      overrides: [connectivityApiProvider.overrideWithValue(connectivity), phoneWatchProvider.overrideWithValue(watch)],
    );
    addTearDown(container.dispose);
    final kept = container.listen(isOfflineProvider, (_, _) {});
    addTearDown(kept.close);
    expect(await container.read(isOfflineProvider.future), isFalse);

    connectivity.network = [];
    watch.told.add(PhoneChange.network);
    expect(await container.read(isOfflineProvider.future), isTrue);

    connectivity.network = [NetworkCapability.cellular];
    watch.told.add(PhoneChange.network);
    expect(await container.read(isOfflineProvider.future), isFalse);
  });
}
