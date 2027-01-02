import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/optimize_storage.service.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/small_copies.provider.dart';
import 'package:immich_mobile/providers/offline_previews.provider.dart';
import 'package:immich_mobile/providers/optimize_storage.provider.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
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
    // (first: all that follows relies on the records of what left)
    await _try('removals that broke off', () => _ref.read(cleanupServiceProvider).settle());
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
    await _try('leftovers of small copies', () => _ref.read(smallCopiesProvider).clearLeftovers());
    // (takes a while when many are missing)
    unawaited(_try('missing small copies', _makeMissingCopies));
    // (takes a while the first time)
    unawaited(_try('details of the photos', _readDetails));
    // (takes long the first time)
    unawaited(_try('offline previews', () => _ref.read(offlinePreviewsProvider).run()));
    unawaited(_try('photos ready to be removed', _prepareRemoval));
    // (may wait for an answer to Android's question)
    unawaited(_try('hidden photos', _finishHiding));
  }

  Future<void> _prepareRemoval() async {
    await _ref.read(optimizeStorageProvider).prepare(limit: OptimizeStorage.inFront);
    _ref.invalidate(optimizeOfferProvider);
    _ref.invalidate(optimizeReadyProvider);
  }

  Future<void> _readDetails() =>
      _reading ??= _ref.read(assetServiceProvider).readPhone().whenComplete(() => _reading = null);

  Future<void> _finishHiding() async {
    // Android asks only while the app is in front
    if (WidgetsBinding.instance.lifecycleState case null || AppLifecycleState.resumed) {
      final finisher = await _ref.read(hideFinisherProvider.future);
      await finisher?.resume();
      if (await _isUnmetered()) {
        await finisher?.putBack();
      }
    }
  }

  Future<void> _makeMissingCopies() async {
    // (a photo that the app may not see can still be there)
    final access = await _ref.read(galleryPermissionNotifier.notifier).getGalleryPermissionStatus();
    if (access == .granted && DrimeService.isRunning && await _isUnmetered()) {
      await _ref.read(cleanupServiceProvider).makeMissingCopies();
    }
  }

  Future<bool> _isUnmetered() async =>
      (await _ref.read(connectivityApiProvider).getCapabilities()).contains(NetworkCapability.unmetered);

  Future<void> _try(String what, Future<void> Function() work) async {
    try {
      await work();
    } catch (error, stack) {
      _log.warning('Upkeep failed: $what', error, stack);
    }
  }
}
