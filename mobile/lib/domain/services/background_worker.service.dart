import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/data_controller.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/background_visit.dart';
import 'package:immich_mobile/domain/models/backup_rules.dart';
import 'package:immich_mobile/domain/services/hash.service.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/log.service.dart';
import 'package:immich_mobile/domain/services/optimize_storage.service.dart';
import 'package:immich_mobile/domain/services/sync_linked_album.service.dart';
import 'package:immich_mobile/domain/services/sync_stream.service.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_hearts.dart';
// ignore: library_prefixes
import 'package:immich_mobile/entities/store.entity.dart' as dbStore;
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/background_history.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/platform/background_worker_lock_api.g.dart';
import 'package:immich_mobile/providers/backup/background_history.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/cancel.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/sync.provider.dart';
import 'package:immich_mobile/providers/offline_previews.provider.dart';
import 'package:immich_mobile/providers/optimize_storage.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:immich_mobile/services/backup_gate.dart';
import 'package:immich_mobile/services/backup_glance.dart';
import 'package:immich_mobile/services/backup_notices.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/services/localization.service.dart';
import 'package:immich_mobile/services/share_inbox.dart';
import 'package:immich_mobile/services/widget.service.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:logging/logging.dart';

class BackgroundWorkerFgService {
  final BackgroundWorkerFgHostApi _foregroundHostApi;

  const BackgroundWorkerFgService(this._foregroundHostApi);

  /// With the backup off nothing wakes the app for it, only for looking at pictures on the charger.
  Future<void> enable() => _foregroundHostApi.enable(SettingsRepository.instance.appConfig.backup.enabled);

  Future<void> saveNotificationMessage(String title, String body, String stopLabel) =>
      _foregroundHostApi.saveNotificationMessage(title, body, stopLabel);

  /// The backup in the app begins, with [left] items. It goes on when the app is left (`BackupHold`). [isAsked]:
  /// somebody started it with a tap, so Android gives it a longer time, with a notification.
  Future<void> backupBegan({required bool isAsked, required int left}) async {
    if (CurrentPlatform.isAndroid) {
      await _foregroundHostApi.backupBegan(isAsked, left);
    }
  }

  Future<void> backupProgress(String text, {required int done, required int total}) async {
    if (CurrentPlatform.isAndroid) {
      await _foregroundHostApi.backupProgress(text, done, total);
    }
  }

  Future<void> backupEnded() async {
    if (CurrentPlatform.isAndroid) {
      await _foregroundHostApi.backupEnded();
    }
  }

  /// Originals come back, and go on when the app is left. [title] and [stopLabel]: what the notification says.
  Future<void> restoreBegan({required String title, required String stopLabel}) async {
    if (CurrentPlatform.isAndroid) {
      await _foregroundHostApi.restoreBegan(title, stopLabel);
    }
  }

  Future<void> backUpAfterLeaving() async {
    if (CurrentPlatform.isAndroid) {
      await _foregroundHostApi.backUpAfterLeaving();
    }
  }

  Future<bool> isCharging() async => CurrentPlatform.isAndroid && await _foregroundHostApi.isCharging();

  Future<void> configure({int? minimumDelaySeconds, bool? requireCharging}) {
    final backup = SettingsRepository.instance.appConfig.backup;
    return _foregroundHostApi.configure(
      BackgroundWorkerSettings(
        minimumDelaySeconds: minimumDelaySeconds ?? backup.triggerDelay,
        requiresCharging: requireCharging ?? backup.requireCharging,
      ),
    );
  }

  Future<void> disable() => _foregroundHostApi.disable();

  Future<bool> wasLaunchedInBackground() => _foregroundHostApi.wasLaunchedInBackground();
}

class BackgroundWorkerBgService extends BackgroundWorkerFlutterApi {
  ProviderContainer? _ref;
  final DataController _dataController;
  final BackgroundWorkerBgHostApi _backgroundHostApi;
  final _cancellationToken = Completer<void>();
  final Logger _logger = Logger('BackgroundWorkerBgService');
  late LocalSyncService _localSyncService;
  late SyncStreamService _remoteSyncService;
  late HashService _hashService;

  bool _isCleanedUp = false;

  /// For "Recent Activity": what runs now, how much it has sent, and whether Android stopped it
  late final BackgroundHistoryRepository _history;
  BackgroundVisit? _visit;
  int _sent = 0;
  bool _isStopped = false;

  BackgroundWorkerBgService({
    required this._dataController,
    required ApiService apiService,
    List<Override> overrides = const [],
  }) : _backgroundHostApi = BackgroundWorkerBgHostApi() {
    final ref = ProviderContainer(
      overrides: [
        cancellationProvider.overrideWithValue(_cancellationToken),
        ...Store.overrideWith(dataController: _dataController, apiService: apiService),
        ...overrides,
      ],
    );
    _ref = ref;
    _history = ref.read(backgroundHistoryRepositoryProvider);
    _localSyncService = ref.read(localSyncServiceProvider);
    _remoteSyncService = ref.read(syncStreamServiceProvider);
    _hashService = ref.read(hashServiceProvider);
    BackgroundWorkerFlutterApi.setUp(this);
  }

  bool get _isBackupEnabled => SettingsRepository.instance.appConfig.backup.enabled;

  Future<void> init() async {
    try {
      await Future.wait(
        [
          loadTranslations(),
          workerManagerPatch.init(dynamicSpawning: true),
          // Initialize the file downloader
          FileDownloader().configure(
            globalConfig: [
              // maxConcurrent: 6, maxConcurrentByHost(server):6, maxConcurrentByGroup: 3
              (Config.holdingQueue, (6, 6, 3)),
            ],
          ),
          FileDownloader().trackTasks(),
        ].nonNulls,
      );

      configureFileDownloaderNotifications();

      // Notify the host that the background worker service has been initialized and is ready to use
      unawaited(_backgroundHostApi.onInitialized());
    } catch (error, stack) {
      _logger.severe("Failed to initialize background worker", error, stack);
      unawaited(_backgroundHostApi.close());
    }
  }

  /// Does [work] and notes it for "Recent Activity"
  Future<T> _noted<T>(BackgroundVisitKind kind, Future<T> Function() work) async {
    final visit = _visit = BackgroundVisit(kind, DateTime.now());
    await _history.note(visit);
    try {
      return await work();
    } finally {
      await _noteEnd(visit);
    }
  }

  Future<void> _noteEnd(BackgroundVisit visit) => _history.note(
    BackgroundVisit(
      visit.kind,
      visit.at,
      length: DateTime.now().difference(visit.at),
      saved: _sent,
      isStopped: _isStopped,
    ),
  );

  @override
  Future<BackgroundRun> onAndroidUpload(int? maxMinutes) => _noted(.check, () => _upload(maxMinutes));

  Future<BackgroundRun> _upload(int? maxMinutes) async {
    final hashTimeout = Duration(minutes: _isBackupEnabled ? 3 : 6);
    final backupTimeout = maxMinutes != null ? Duration(minutes: maxMinutes - 1) : null;
    await _optimizeDB();
    return _backgroundLoop(
      hashTimeout: hashTimeout,
      backupTimeout: backupTimeout,
      debugLabel: 'Android background upload',
    );
  }

  /// On the charger, without a backup and without a connection as well: one is not needed for photos on the phone.
  @override
  Future<BackgroundRun> onAndroidLook(int maxMinutes) => _noted(.look, () => _look(maxMinutes));

  Future<BackgroundRun> _look(int maxMinutes) async {
    try {
      if (DrimeService.isRunning) {
        await DrimeService.instance.wakeAgents().timeout(const Duration(minutes: 1), onTimeout: () {});
      }
      final sw = Stopwatch()..start();
      final isMore = DrimeService.isRunning && await DrimeService.instance.look(maxMinutes - 1);
      // what is left of the time goes to the previews of photos that are only in Drime, and to checking which photos
      // here could be removed
      bool isTimeUp() => sw.elapsed >= Duration(minutes: maxMinutes - 1);
      await _ref?.read(offlinePreviewsProvider).run(isTimeUp: isTimeUp);
      if (DrimeService.isRunning) {
        await _ref
            ?.read(optimizeStorageProvider)
            .prepare(limit: OptimizeStorage.atNight, isTimeUp: isTimeUp, announce: true);
      }
      return isMore ? .more : .done;
    } catch (error, stack) {
      _logger.warning('Could not look at pictures', error, stack);
      return .done;
    } finally {
      await _cleanup();
    }
  }

  @override
  Future<void> onIosUpload(bool isRefresh, int? maxSeconds) async {
    _logger.info('iOS background upload started with maxSeconds: ${maxSeconds}s');
    final sw = Stopwatch()..start();
    try {
      final budget = maxSeconds != null ? Duration(seconds: maxSeconds - 1) : null;

      // Only for Background Processing tasks
      if (maxSeconds == null) {
        await _optimizeDB();
      }

      // Run sync local, sync remote, hash and backup concurrently so the bg
      // refresh task (20s budget) can make progress on all four instead of
      // racing them sequentially. Hash tolerates stale reads, but a new backup
      // batch waits for the remote sync. The single budget caps the
      // whole batch; no phase needs its own timeout.
      final remoteSync = _remoteSyncService.sync();
      final all = Future.wait<dynamic>([
        _localSyncService.sync(),
        remoteSync,
        _hashService.hashAssets(),
        _handleBackup(
          remoteSync: remoteSync.then((ok) => ok && !_cancellationToken.isCompleted).catchError((_) => false),
        ),
      ]);
      if (budget != null) {
        await all.timeout(
          budget,
          onTimeout: () {
            if (!_cancellationToken.isCompleted) {
              _logger.warning("iOS background upload timed out after ${budget.inSeconds}s, cancelling tasks");
              _cancellationToken.complete();
            }
            return <dynamic>[];
          },
        );
      } else {
        await all;
      }
    } catch (error, stack) {
      _logger.severe("Failed to complete iOS background upload", error, stack);
    } finally {
      sw.stop();
      _logger.info("iOS background upload completed in ${sw.elapsed.inSeconds}s");
      await _cleanup();
    }
  }

  Future<BackgroundRun> _backgroundLoop({
    required Duration hashTimeout,
    required Duration? backupTimeout,
    required String debugLabel,
  }) async {
    _logger.info(
      '$debugLabel started hashTimeout: ${hashTimeout.inSeconds}s, backupTimeout: ${backupTimeout?.inMinutes ?? '~'}m',
    );
    final sw = Stopwatch()..start();
    try {
      if (!await _syncAssets()) {
        _logger.warning("Remote sync did not complete successfully, skipping backup");
        await _tellAboutRun(sent: 0, isFinished: false);
        return .retry;
      }

      if (!_isCleanedUp && DrimeService.isRunning) {
        await _ref?.read(phoneHeartsProvider).look();
      }
      // The backup reads what it sends by itself. The rest is read beside it, and never holds it up.
      final hashFuture = _hashService.hashAssets();
      // no new file is begun shortly before the end, so that the last one can be finished
      final lastStart = backupTimeout == null ? null : backupTimeout - const Duration(minutes: 1);
      final backupFuture = _handleBackup(
        remoteSync: Future.value(true),
        isTimeUp: () => lastStart != null && sw.elapsed >= lastStart,
      );
      Timer? cancelTimer;
      if (backupTimeout != null) {
        cancelTimer = Timer(backupTimeout, () {
          if (!_cancellationToken.isCompleted) {
            _logger.warning("$debugLabel timed out after ${backupTimeout.inMinutes}m, cancelling backup");
            _cancellationToken.complete();
          }
        });
      }
      final BackgroundRun result;
      try {
        result = await backupFuture;
        final rest = backupTimeout == null ? hashTimeout : backupTimeout - sw.elapsed;
        await hashFuture.timeout(rest < hashTimeout ? rest : hashTimeout, onTimeout: () {});
      } finally {
        cancelTimer?.cancel();
      }
      if (!_isCleanedUp && DrimeService.isRunning) {
        await _ref?.read(widgetServiceProvider).update(age: const Duration(hours: 12));
      }
      // what assistants changed waits for the app to come: a minute for it
      if (!_isCleanedUp && DrimeService.isRunning) {
        await DrimeService.instance.wakeAgents().timeout(const Duration(minutes: 1), onTimeout: () {});
      }
      // what is left of the time is for finding people and text in the pictures
      final left = (backupTimeout ?? Duration.zero) - sw.elapsed;
      if (left.inMinutes > 0 && !_isCleanedUp && DrimeService.isRunning) {
        await DrimeService.instance.look(left.inMinutes).catchError((_) => false);
      }
      return result;
    } catch (error, stack) {
      _logger.severe("Failed to complete $debugLabel", error, stack);
      return .retry;
    } finally {
      sw.stop();
      _logger.info("$debugLabel completed in ${sw.elapsed.inSeconds}s");
      final hasEnded = DrimeService.isRunning && await ReconnectNotice.tell().catchError((_) => false);
      await _cleanup();
      if (hasEnded) {
        // nothing to do in the background until the person signs in again; this ends the present run as well
        await BackgroundWorkerFgService(BackgroundWorkerFgHostApi()).disable();
      }
    }
  }

  @override
  Future<void> cancel() async {
    _logger.warning("Background worker cancelled");
    _isStopped = true;
    // (noted at once: Android may not wait for the work to end)
    if (_visit case final visit?) {
      await _noteEnd(visit);
    }
    try {
      await _cleanup();
    } catch (error, stack) {
      dPrint(() => 'Failed to cleanup background worker: $error with stack: $stack');
    }
  }

  Future<void> _optimizeDB() async {
    try {
      await (_dataController.db.optimize(allTables: true), _dataController.logDb.optimize()).wait;
    } catch (error, stack) {
      dPrint(() => "Error during background worker optimize: $error, $stack");
    }
  }

  Future<void> _cleanup() async {
    await runZonedGuarded(_handleCleanup, (error, stack) {
      dPrint(() => "Error during background worker cleanup: $error, $stack");
    });
  }

  Future<void> _handleCleanup() async {
    // If ref is null, it means the service was never initialized properly
    if (_isCleanedUp || _ref == null) {
      return;
    }

    try {
      _isCleanedUp = true;
      final nativeSyncApi = _ref?.read(nativeSyncApiProvider);

      _logger.info("Cleaning up background worker");
      if (!_cancellationToken.isCompleted) {
        _cancellationToken.complete();
      }

      // Workers share one sqlite connection, so DB teardown must wait until every worker has stopped using it.
      await Future.wait([if (nativeSyncApi != null) nativeSyncApi.cancelHashing()]);
      await workerManagerPatch.dispose().catchError((_) async {});
      await Future.wait([LogService.I.dispose(), dbStore.Store.dispose()]);
      await _dataController.close();

      _ref?.dispose();
      _ref = null;
    } catch (error, stack) {
      dPrint(() => 'Failed to cleanup background worker: $error with stack: $stack');
    }
  }

  Future<BackgroundRun> _handleBackup({required Future<bool> remoteSync, bool Function()? isTimeUp}) async {
    final result = await runZonedGuarded<Future<BackgroundRun>>(() async {
      if (_isCleanedUp) {
        return .done;
      }

      // it goes on at a later wake-up
      if (CurrentPlatform.isAndroid && (await _ref?.read(batterySaverProvider)() ?? false)) {
        _logger.info("Battery saver is on. Nothing is sent in the background");
        return .done;
      }

      if (CurrentPlatform.isAndroid && !_cancellationToken.isCompleted) {
        await _ref?.read(waitingSharesProvider.notifier).send();
      }

      if (!_isBackupEnabled) {
        _logger.info("Backup is disabled. Skipping backup routine");
        return .done;
      }

      final currentUser = _ref?.read(currentUserProvider);
      if (currentUser == null) {
        _logger.warning("No current user found. Skipping backup from background");
        return .done;
      }

      if (CurrentPlatform.isIOS) {
        await _ref?.read(backupProvider.notifier).startBackupWithURLSession(currentUser.id, remoteSync);
        await remoteSync;
        await _syncLinkedAlbums(currentUser.id);
        return .done;
      }

      final uploadService = _ref?.read(foregroundUploadServiceProvider);
      var failed = 0;
      String? full;
      var unlinked = 0;
      Future<void>? albumSync;
      final glance = _ref?.read(backupGlanceProvider);
      await glance?.tell(isWorking: true);
      // the notification appears with the first file that is sent: a look for new photos alone shows nothing
      final left = await _countLeft(currentUser.id);
      var isShowing = false;
      void show() {
        isShowing = true;
        _showProgress(done: _sent, total: max(left, _sent));
      }

      final isFinished = await uploadService?.uploadCandidates(
        currentUser.id,
        _cancellationToken,
        callbacks: UploadCallbacks(
          onProgress: (_, _, _, _) {
            if (!isShowing) {
              show();
            }
          },
          onSuccess: (_, _) {
            unlinked += 1;
            _sent += 1;
            show();
            // Sync albums without blocking uploads, skip if one is already running
            if (unlinked >= 10 && albumSync == null) {
              unlinked = 0;
              albumSync = _syncLinkedAlbums(currentUser.id).whenComplete(() => albumSync = null);
            }
          },
          onError: (_, _) => failed += 1,
          onEnd: (failure, status) => full = status == DrimeException.isFull ? failure.reason : null,
        ),
        useSequentialUpload: true,
        isTimeUp: isTimeUp,
      );
      await albumSync;
      _logger.info("Background backup finished, $failed uploads failed");
      final hasSynced = await _syncLinkedAlbums(currentUser.id);
      if (_sent > 0 && !hasSynced && !_isCleanedUp) {
        // (what is left is counted in the database)
        await _remoteSyncService.sync().catchError((_) => false);
      }
      await glance?.tell(isChecked: isFinished ?? true);
      await _tellAboutRun(sent: _sent, isFinished: isFinished ?? true, full: full);
      // One photo that fails has its own times to be tried again. The run is repeated only if it was cut short.
      return BackupRules.afterRun(
        isFinished: isFinished ?? true,
        isTimeUp: _cancellationToken.isCompleted || (isTimeUp?.call() ?? false),
        sent: _sent,
      );
    }, (error, stack) => dPrint(() => "Error in backup zone $error, $stack"));
    return result ?? .retry;
  }

  /// How many are to be sent, for the notification only. 0 if that can't be told.
  Future<int> _countLeft(String userId) async {
    try {
      return (await _ref!.read(driftProvider).backupRepository.getAllCounts(userId)).remainder;
    } catch (error) {
      _logger.fine('What is left could not be counted: $error');
      return 0;
    }
  }

  void _showProgress({required int done, required int total}) {
    final text = StaticTranslations.instance.backup_progress(done: done, total: total);
    unawaited(
      _backgroundHostApi.showProgress(text, done, total).catchError((Object error) {
        _logger.fine('The notification could not be shown: $error');
      }),
    );
  }

  /// Never fails.
  Future<void> _tellAboutRun({required int sent, required bool isFinished, String? full}) async {
    try {
      final user = _ref?.read(currentUserProvider);
      if (_isCleanedUp || user == null || !_isBackupEnabled) {
        return;
      }
      final (total: _, :remainder, processing: _) = await _ref!
          .read(driftProvider)
          .backupRepository
          .getAllCounts(user.id);
      await _ref?.read(backupNoticesProvider).afterRun(sent: sent, left: remainder, isFinished: isFinished, full: full);
    } catch (error, stack) {
      _logger.warning('Could not tell how the backup went', error, stack);
    }
  }

  /// Whether the database knows what was sent
  Future<bool> _syncLinkedAlbums(String userId) async {
    final hasLinks = SettingsRepository.instance.appConfig.backup.syncAlbums;
    if (_cancellationToken.isCompleted ||
        !hasLinks && !(await _ref?.read(driftProvider).remoteAlbumRepository.hasWishes() ?? false)) {
      return false;
    }

    try {
      await _remoteSyncService.sync();
      final service = _ref?.read(syncLinkedAlbumServiceProvider);
      await service?.fulfilWishes(userId, cancellation: _cancellationToken);
      if (hasLinks) {
        await service?.syncLinkedAlbums(userId, cancellation: _cancellationToken);
      }
      await _ref?.read(assetServiceProvider).sendWaiting(userId);
    } catch (error, stack) {
      _logger.warning("Failed to sync linked albums", error, stack);
    }
    return true;
  }

  Future<bool> _syncAssets() async {
    await _localSyncService.sync();
    if (_isCleanedUp) {
      return false;
    }

    final isSuccess = await _remoteSyncService.sync();
    return isSuccess;
  }
}

class BackgroundWorkerLockService {
  final BackgroundWorkerLockApi _hostApi;
  const BackgroundWorkerLockService(this._hostApi);

  Future<void> lock() async {
    if (CurrentPlatform.isAndroid) {
      return _hostApi.lock();
    }
  }

  Future<void> unlock() async {
    if (CurrentPlatform.isAndroid) {
      return _hostApi.unlock();
    }
  }
}

/// Native entry invoked from the background worker. If renaming or moving this to a different
/// library, make sure to update the entry points and URI in native workers as well
@pragma('vm:entry-point')
Future<void> backgroundSyncNativeEntrypoint() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();

  final drime = await DrimeService.start(isInBackground: true);
  final (dataController, apiService) = await Bootstrap.initDomain(shouldBufferLogs: false, disableStoreWatching: true);
  drime.forwardLogs();
  await drime.attach(apiService);
  await BackgroundWorkerBgService(dataController: dataController, apiService: apiService).init();
}
