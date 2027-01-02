import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/app_life_cycle.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/backup_gate.dart';
import 'package:immich_mobile/services/share_inbox.dart';
import 'package:logging/logging.dart';

final phoneWatchProvider = Provider<PhoneWatch>((ref) {
  final watch = PhoneWatch(ref);
  ref.onDispose(watch.dispose);
  return watch;
});

/// A new value each time the network, the charger or the photos changed
final phoneChangesProvider = StreamProvider.autoDispose<PhoneChange>((ref) => ref.watch(phoneWatchProvider).changes);

/// While the app is open: the backup goes on by itself as soon as it may, and what is new on the phone is read, shown and
/// backed up (`Connectivity` and `BackupEngine.libraryChanged` of the iPhone app).
class PhoneWatch implements PhoneEvents {
  /// Several changes in a row are one
  static const _settle = Duration(seconds: 3);

  /// The network can come and go: no more than one start in this time
  static const _gap = Duration(seconds: 30);

  final Ref _ref;
  final _log = Logger('PhoneWatch');
  final _changes = StreamController<PhoneChange>.broadcast();
  Timer? _reading;
  Timer? _next;
  Timer? _pause;
  DateTime? _last;
  bool _isReading = false;

  PhoneWatch(this._ref);

  Stream<PhoneChange> get changes => _changes.stream;

  void start() {
    PhoneEvents.setUp(this);
    unawaited(
      _ref.read(connectivityApiProvider).watch().catchError((Object error, StackTrace stack) {
        _log.warning('The phone tells nothing about its network and photos', error, stack);
      }),
    );
    _ref.listen(currentUserProvider.select((user) => user?.id), (_, _) => _plan());
    _ref.listen(reconnectProvider, (_, _) => _sendShared());
    // what rested while originals came back goes on
    _ref.listen(isRestoreBusyProvider, (wasBusy, isBusy) {
      if (wasBusy == true && !isBusy) {
        goOn(isAtOnce: true);
      }
    });
    _ref.listen(appConfigProvider.select((config) => config.backup), (before, now) {
      if (before?.enabled != now.enabled) {
        _plan();
      }
      if (before?.useCellularForPhotos != now.useCellularForPhotos) {
        _tellNetwork(now);
      }
      if (before?.pausedUntil != now.pausedUntil) {
        _waitForPause(now);
      }
      if (_letsMore(before, now)) {
        goOn(isAtOnce: true);
      }
    });
    final config = _ref.read(appConfigProvider).backup;
    _waitForPause(config);
    _tellNetwork(config);
  }

  void _tellNetwork(BackupConfig config) {
    if (DrimeService.isRunning) {
      unawaited(DrimeService.instance.useMobileData(config.useCellularForPhotos));
    }
  }

  /// What other apps shared goes also with the backup off or paused, as in the iPhone app.
  void _sendShared() {
    if (_ref.read(currentUserProvider) != null && !_ref.read(reconnectProvider)) {
      unawaited(_ref.read(waitingSharesProvider.notifier).send());
    }
  }

  /// Hidden photos that are still on this phone may have waited for Wi-Fi.
  void _finishHiding() {
    unawaited(
      _ref.read(hideFinisherProvider.future).then((finisher) => finisher?.resume()).catchError((
        Object error,
        StackTrace stack,
      ) {
        _log.warning('Hidden photos could not leave the phone', error, stack);
      }),
    );
  }

  static bool _letsMore(BackupConfig? before, BackupConfig now) =>
      before != null &&
      (before.requireCharging && !now.requireCharging ||
          !before.useCellularForPhotos && now.useCellularForPhotos ||
          !before.useCellularForVideos && now.useCellularForVideos);

  /// What may wake the app in the background. (Signing out ends all of it, see `AuthService`.)
  void _plan() {
    if (_ref.read(currentUserProvider) != null && !_ref.read(reconnectProvider)) {
      unawaited(
        _ref.read(backgroundWorkerFgServiceProvider).enable().catchError((Object error, StackTrace stack) {
          _log.warning('Could not plan the work in the background', error, stack);
        }),
      );
    }
  }

  void _waitForPause(BackupConfig config) {
    _pause?.cancel();
    final left = config.pausedUntil?.difference(DateTime.now());
    if (left != null && !left.isNegative) {
      _pause = Timer(left + const Duration(seconds: 1), () => goOn(isAtOnce: true));
    }
  }

  bool get _isInFront => const [
    AppLifeCycleEnum.active,
    AppLifeCycleEnum.resumed,
    AppLifeCycleEnum.inactive,
  ].contains(_ref.read(appStateProvider));

  @override
  void onChanged(PhoneChange change) {
    _changes.add(change);
    if (!_isInFront) {
      // (coming back, the app looks at everything anyway)
      return;
    }
    if (change != .photos) {
      _sendShared();
      _finishHiding();
      goOn();
    } else {
      _reading?.cancel();
      _reading = Timer(_settle, () => unawaited(_read()));
    }
  }

  /// Starts the backup if it may run now and something is left.
  void goOn({bool isAtOnce = false}) {
    final since = _last == null ? _gap : DateTime.now().difference(_last!);
    if (!isAtOnce && since < _gap) {
      _next ??= Timer(_gap - since, () {
        _next = null;
        goOn();
      });
      return;
    }
    unawaited(
      _start().catchError((Object error, StackTrace stack) {
        _log.warning('The backup could not go on', error, stack);
      }),
    );
  }

  Future<void> _start() async {
    final user = _ref.read(currentUserProvider);
    if (user == null || !_isInFront || !_ref.read(appConfigProvider).backup.enabled) {
      return;
    }
    if (await _ref.read(backupGateProvider).waitsFor() != null) {
      return;
    }
    final backup = _ref.read(backupProvider.notifier);
    await backup.getBackupStatus(user.id);
    if (_ref.read(backupProvider).remainderCount > 0) {
      _last = DateTime.now();
      await backup.startForegroundBackup(user.id);
    }
  }

  Future<void> _read() async {
    if (_isReading) {
      // once more when that is done
      _reading = Timer(_settle, () => unawaited(_read()));
      return;
    }
    _isReading = true;
    try {
      final sync = _ref.read(backgroundSyncProvider);
      await sync.syncLocal(full: true);
      goOn(isAtOnce: true);
      await sync.hashAssets();
    } catch (error, stack) {
      _log.warning('What is new on the phone could not be read', error, stack);
    } finally {
      _isReading = false;
    }
  }

  void dispose() {
    PhoneEvents.setUp(null);
    _reading?.cancel();
    _next?.cancel();
    _pause?.cancel();
    unawaited(_changes.close());
  }
}
