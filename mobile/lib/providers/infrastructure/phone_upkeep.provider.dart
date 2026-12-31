import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/small_copies.provider.dart';
import 'package:logging/logging.dart';

final phoneUpkeepProvider = Provider(PhoneUpkeep.new);

/// What is put in order on this phone each time the app has looked at the photos here and in Drime, at the start and when
/// it comes back to the front.
class PhoneUpkeep {
  static final _log = Logger('PhoneUpkeep');

  final Ref _ref;

  const PhoneUpkeep(this._ref);

  Future<void> run() async {
    if (DrimeService.isRunning) {
      final freed = _ref.read(driftProvider).freedAssetRepository;
      await _try('photos that left the phone', () async => DrimeService.instance.freed(await freed.getRemoteIds()));
    }
    await _try('small copies', () => _ref.read(smallCopiesProvider).tidy());
    // (may wait for an answer to Android's question)
    unawaited(_try('hidden photos', _finishHiding));
  }

  Future<void> _finishHiding() async {
    // Android asks only while the app is in front
    if (WidgetsBinding.instance.lifecycleState case null || AppLifecycleState.resumed) {
      await (await _ref.read(hideFinisherProvider.future))?.resume();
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
