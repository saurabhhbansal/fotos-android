import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/small_copies.provider.dart';
import 'package:logging/logging.dart';

final phoneUpkeepProvider = Provider(PhoneUpkeep.new);

/// What is put in order on this phone each time the app has looked at the photos here and in Drime, at the start and when
/// it comes back to the front.
class PhoneUpkeep {
  static final _log = Logger('PhoneUpkeep');

  final Ref _ref;

  Future<void>? _reading;

  PhoneUpkeep(this._ref);

  Future<void> run() async {
    ({Set<String> gone, bool knowsAll})? gone;
    if (DrimeService.isRunning) {
      final freed = _ref.read(driftProvider).freedAssetRepository;
      await _try('photos that left the phone', () async {
        gone = await DrimeService.instance.goneFromDrime(await freed.getRemoteIds());
      });
    }
    await _try('small copies', () async {
      final copies = _ref.read(smallCopiesProvider);
      await copies.tidy();
      if (gone case (:final gone, :final knowsAll)?) {
        if (await copies.showAlone(gone: gone, knowsAll: knowsAll)) {
          await _ref.read(backgroundSyncProvider).syncLocal(full: true);
        }
      }
    });
    // (takes a while the first time)
    unawaited(_try('details of the photos', _readDetails));
    // (may wait for an answer to Android's question)
    unawaited(_try('hidden photos', _finishHiding));
  }

  Future<void> _readDetails() =>
      _reading ??= _ref.read(assetServiceProvider).readPhone().whenComplete(() => _reading = null);

  Future<void> _finishHiding() async {
    // Android asks only while the app is in front
    if (WidgetsBinding.instance.lifecycleState case null || AppLifecycleState.resumed) {
      final finisher = await _ref.read(hideFinisherProvider.future);
      await finisher?.resume();
      final network = await _ref.read(connectivityApiProvider).getCapabilities();
      if (network.contains(NetworkCapability.unmetered)) {
        await finisher?.putBack();
      }
    }
  }

  Future<void> _try(String what, Future<void> Function() work) async {
    try {
      await work();
    } catch (error, stack) {
      _log.warning('Upkeep failed: $what', error, stack);
    }
  }
}
