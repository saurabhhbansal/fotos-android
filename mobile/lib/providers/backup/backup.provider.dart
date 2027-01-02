import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/background_visit.dart';
import 'package:immich_mobile/domain/models/backup_rules.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/domain/services/app_hold.service.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/background_history.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/app_hold.provider.dart';
import 'package:immich_mobile/providers/backup/background_history.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/sync_status.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/background_upload.service.dart';
import 'package:immich_mobile/services/backup_gate.dart';
import 'package:immich_mobile/services/backup_glance.dart';
import 'package:immich_mobile/services/backup_notices.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/services/keep_awake.dart';
import 'package:immich_mobile/utils/upload_speed_calculator.dart';
import 'package:logging/logging.dart';

part 'backup.provider.freezed.dart';

@freezed
abstract class UploadStatus with _$UploadStatus {
  const factory UploadStatus({
    required String taskId,
    required String filename,
    required double progress,
    required int fileSize,
    required String networkSpeedAsString,
    bool? isFailed,
    String? error,
  }) = _UploadStatus;
}

enum BackupError { none, syncFailed }

@freezed
abstract class BackupState with _$BackupState {
  const factory BackupState({
    required int totalCount,
    required int backupCount,
    required int remainderCount,
    required int processingCount,
    required bool isSyncing,
    @Default(BackupError.none) BackupError error,

    /// A backup is under way
    @Default(false) bool isRunning,

    /// Why the last one ended before its time
    String? stopped,
    required Map<String, UploadStatus> uploadItems,
    @Default({}) Map<String, double> iCloudDownloadProgress,
  }) = _BackupState;
}

final backupProvider = StateNotifierProvider<BackupNotifier, BackupState>((ref) {
  return BackupNotifier(
    ref.watch(foregroundUploadServiceProvider),
    ref.watch(backgroundUploadServiceProvider),
    UploadSpeedManager(),
    phone: ref.watch(backgroundWorkerFgServiceProvider),
    hold: ref.watch(appHoldProvider),
    glance: ref.watch(backupGlanceProvider),
    gate: ref.watch(backupGateProvider),
    notices: ref.watch(backupNoticesProvider),
    history: ref.watch(backgroundHistoryRepositoryProvider),
  );
});

class BackupNotifier extends StateNotifier<BackupState> {
  BackupNotifier(
    this._foregroundUploadService,
    this._backgroundUploadService,
    this._uploadSpeedManager, {
    this._phone,
    AppHold? hold,
    this._glance,
    this._gate,
    this._notices,
    this._history,
  }) : _hold = hold ?? (_phone == null ? null : AppHold(_phone)),
       super(
         const BackupState(
           totalCount: 0,
           backupCount: 0,
           remainderCount: 0,
           processingCount: 0,
           isSyncing: false,
           uploadItems: {},
           error: BackupError.none,
         ),
       );

  final ForegroundUploadService _foregroundUploadService;
  final BackgroundUploadService _backgroundUploadService;
  final UploadSpeedManager _uploadSpeedManager;

  final BackgroundWorkerFgService? _phone;

  /// Keeps the app going after it was left
  final AppHold? _hold;

  /// The widget "Backup"
  final BackupGlance? _glance;
  final BackupGate? _gate;
  final BackupNotices? _notices;

  /// "Recent Activity"
  final BackgroundHistoryRepository? _history;
  Completer<void>? _cancelToken;
  bool _isAsked = false;
  bool _hasRun = false;
  int _left = 0;
  int _done = 0;
  DateTime? _lastTold;
  DateTime? _lastGlance;
  Timer? _awakeTimer;
  Future<void>? _run;

  /// The photos still to be sent: the numbers shown are counted from them, each once.
  Set<String> _remaining = {};

  /// Sent by this app, and the database may not know it yet (it learns it from the next look into Drime, [readDrime])
  final Set<String> _sent = {};
  String? _sentBy;

  final _logger = Logger("BackupNotifier");

  /// Remove upload item from state
  void _removeUploadItem(String taskId) {
    if (!mounted) {
      _logger.warning("Skip _removeUploadItem: notifier disposed");
      return;
    }
    if (state.uploadItems.containsKey(taskId)) {
      final updatedItems = Map<String, UploadStatus>.from(state.uploadItems);
      updatedItems.remove(taskId);
      state = state.copyWith(uploadItems: updatedItems);
    }
  }

  Future<void> getBackupStatus(String userId) async {
    if (!mounted) {
      _logger.warning("Skip getBackupStatus (pre-call): notifier disposed");
      return;
    }
    final counts = await _foregroundUploadService.getBackupCounts(userId);
    if (!mounted) {
      _logger.warning("Skip getBackupStatus (post-call): notifier disposed");
      return;
    }

    if (_sentBy != userId) {
      _sent.clear();
      _sentBy = userId;
    }
    _remaining = counts.left.difference(_sent);
    state = state.copyWith(
      totalCount: counts.total,
      backupCount: counts.total - _remaining.length,
      remainderCount: _remaining.length,
      processingCount: counts.processing,
    );
  }

  /// Drime was read: the database knows what was sent, also that an edited photo is to be sent again.
  void readDrime() => _sent.clear();

  void updateError(BackupError error) {
    if (!mounted) {
      _logger.warning("Skip updateError: notifier disposed");
      return;
    }
    state = state.copyWith(error: error);
  }

  void updateSyncing(bool isSyncing) {
    state = state.copyWith(isSyncing: isSyncing);
  }

  /// Whether there may be something left to do when the app is left: a backup that runs, or one that never got its turn
  bool get mayHaveMore => _cancelToken != null || !_hasRun;

  Future<void> _tell(Future<void> Function(BackgroundWorkerFgService phone) say) async {
    if (_phone case final phone?) {
      try {
        await say(phone);
      } catch (error, stack) {
        _logger.warning('Could not tell the phone about the backup', error, stack);
      }
    }
  }

  /// [isAsked]: somebody started it with a tap
  Future<void> startForegroundBackup(String userId, {bool isAsked = false}) async {
    _foregroundUploadService.refreshIssues();
    // a run takes up by itself what is added while it goes on
    if (_run case final run? when _cancelToken?.isCompleted == false) {
      _logger.info('A backup is running already, it takes up what is new');
      _isAsked |= isAsked;
      await getBackupStatus(userId);
      if (isAsked && _cancelToken?.isCompleted == false) {
        await _begin();
      }
      return run;
    }

    final cancelToken = Completer<void>();
    _cancelToken = cancelToken;
    _isAsked = isAsked;
    _hasRun = true;
    state = state.copyWith(isRunning: true, stopped: null);
    final run = _backUp(userId, cancelToken);
    _run = run;
    try {
      await run;
    } finally {
      if (_cancelToken == cancelToken) {
        _cancelToken = null;
        _run = null;
        _end();
        if (mounted) {
          state = state.copyWith(isRunning: false);
        }
      }
    }
  }

  Future<void> _backUp(String userId, Completer<void> cancelToken) async {
    state = state.copyWith(error: BackupError.none);

    // TODO: Once the tmp cleanup is fixed, revert this and handle it differently.
    // Since we clean up tmp files whenever a foreground upload starts, we need to cancel ongoing background uploads.
    if (CurrentPlatform.isIOS) {
      await _backgroundUploadService.cancel();
    }

    _logger.info('Backup starts, asked for: $_isAsked');
    await getBackupStatus(userId);
    if (cancelToken.isCompleted) {
      return;
    }
    if (await _gate?.waitsFor() case final wait?) {
      _logger.info('The backup waits: ${wait.name}');
      await _glance?.tell();
      return;
    }
    await _begin();
    _logger.info('${state.remainderCount} of ${state.totalCount} are to be backed up');

    final began = DateTime.now();
    // what a run that was replaced still reports belongs to it
    bool isMine() => !cancelToken.isCompleted;
    String? full;
    final isFinished = await _foregroundUploadService.uploadCandidates(
      userId,
      cancelToken,
      isAsked: () => _isAsked,
      callbacks: UploadCallbacks(
        onProgress: _handleForegroundBackupProgress,
        onSuccess: (id, remoteId) => isMine() ? _handleForegroundBackupSuccess(id, remoteId) : null,
        onError: _handleForegroundBackupError,
        onWait: _removeUploadItem,
        onEnd: (failure, status) {
          full = status == DrimeException.isFull ? failure.reason : null;
          if (mounted && !cancelToken.isCompleted) {
            state = state.copyWith(stopped: failure.reason);
          }
        },
        onSkip: (id) => isMine() ? _handleForegroundBackupSkip(id) : null,
        onICloudProgress: _handleICloudProgress,
      ),
    );
    if (!cancelToken.isCompleted) {
      // counted anew: photos may have been taken while it ran
      await getBackupStatus(userId);
      await _glance?.tell(isChecked: true);
      final isToldOf = _history != null || _notices != null;
      if (isToldOf && !isInFront()) {
        // the app was left while it ran
        if (_done > 0) {
          await _history?.note(
            BackgroundVisit(.continued, began, length: DateTime.now().difference(began), saved: _done),
          );
        }
        await _notices?.afterRun(sent: _done, left: state.remainderCount, isFinished: isFinished, full: full);
      }
    }
  }

  /// (set by tests)
  @visibleForTesting
  bool Function() isInFront = () => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.paused || AppLifecycleState.detached || AppLifecycleState.hidden => false,
    _ => true,
  };

  /// Until this time tomorrow, or until [resume]
  Future<void> pause() async {
    await SettingsRepository.instance.write(.backupPausedUntil, DateTime.now().add(const Duration(days: 1)));
    stopForegroundBackup(reason: 'paused for a day');
    await _glance?.tell();
  }

  Future<void> resume() => SettingsRepository.instance.write(.backupPausedUntil, null);

  Future<void> _begin() async {
    _left = state.remainderCount;
    _done = 0;
    _lastTold = null;
    await _hold?.begin(
      HoldUser.backup,
      isAsked: _isAsked,
      left: _left,
      onStop: () => stopForegroundBackup(reason: 'stopped in the notification'),
    );
    unawaited(_glance?.tell(isWorking: true));
    _lastGlance = DateTime.now();
    _awakeTimer ??= Timer.periodic(const Duration(seconds: 15), (_) => unawaited(_lookAtCharger()));
    await _lookAtCharger();
  }

  void _end() {
    _awakeTimer?.cancel();
    _awakeTimer = null;
    KeepAwake.set(this, isOn: false);
    unawaited(_hold?.end(HoldUser.backup));
  }

  /// The screen stays on while the backup runs on the charger.
  Future<void> _lookAtCharger() => _tell((phone) async {
    final isCharging = await phone.isCharging();
    KeepAwake.set(this, isOn: isCharging && _awakeTimer != null);
  });

  void _countDone() {
    _done += 1;
    final now = DateTime.now();
    if (_lastTold case final last? when now.difference(last) < const Duration(seconds: 1)) {
      return;
    }
    _lastTold = now;
    // (Android counts how often a widget changes)
    if (_lastGlance case final last? when now.difference(last) > const Duration(minutes: 5)) {
      _lastGlance = now;
      unawaited(_glance?.tell(isWorking: true));
    }
    final total = max(_left, _done);
    final text = StaticTranslations.instance.backup_progress(done: _done, total: total);
    unawaited(_hold?.progress(HoldUser.backup, text, done: _done, total: total));
  }

  @override
  void dispose() {
    _awakeTimer?.cancel();
    super.dispose();
  }

  void stopForegroundBackup({required String reason}) {
    if (_cancelToken != null) {
      _logger.info("Foreground backup cancelled: $reason");
      unawaited(_glance?.tell());
      _end();
    }
    _cancelToken?.complete();
    _cancelToken = null;
    _run = null;
    _uploadSpeedManager.clear();
    state = state.copyWith(isRunning: false, uploadItems: {}, iCloudDownloadProgress: {});
  }

  void _handleICloudProgress(String localAssetId, double progress) {
    state = state.copyWith(iCloudDownloadProgress: {...state.iCloudDownloadProgress, localAssetId: progress});

    if (progress >= 1.0) {
      Future.delayed(const Duration(milliseconds: 250), () {
        final updatedProgress = Map<String, double>.from(state.iCloudDownloadProgress);
        updatedProgress.remove(localAssetId);
        state = state.copyWith(iCloudDownloadProgress: updatedProgress);
      });
    }
  }

  void _handleForegroundBackupProgress(String localAssetId, String filename, int bytes, int totalBytes) {
    if (_cancelToken == null) {
      return;
    }

    final progress = totalBytes > 0 ? bytes / totalBytes : 0.0;
    final networkSpeedAsString = _uploadSpeedManager.updateProgress(localAssetId, bytes, totalBytes);
    final currentItem = state.uploadItems[localAssetId];
    if (currentItem != null) {
      state = state.copyWith(
        uploadItems: {
          ...state.uploadItems,
          localAssetId: currentItem.copyWith(
            filename: filename,
            progress: progress,
            fileSize: totalBytes,
            networkSpeedAsString: networkSpeedAsString,
          ),
        },
      );
    } else {
      state = state.copyWith(
        uploadItems: {
          ...state.uploadItems,
          localAssetId: UploadStatus(
            taskId: localAssetId,
            filename: filename,
            progress: progress,
            fileSize: totalBytes,
            networkSpeedAsString: networkSpeedAsString,
          ),
        },
      );
    }
  }

  void _handleForegroundBackupSuccess(String localAssetId, String remoteAssetId) {
    if (!mounted) {
      _logger.warning("Skip _handleForegroundBackupSuccess: notifier disposed");
      return;
    }
    // (a photo taken while the run goes on is not among those counted yet)
    _sent.add(localAssetId);
    if (_remaining.remove(localAssetId)) {
      state = state.copyWith(backupCount: state.totalCount - _remaining.length, remainderCount: _remaining.length);
    }
    _countDone();
    _uploadSpeedManager.removeTask(localAssetId);

    Future.delayed(const Duration(milliseconds: 1000), () {
      _removeUploadItem(localAssetId);
    });
  }

  void _handleForegroundBackupSkip(String localAssetId) {
    if (mounted && _remaining.remove(localAssetId)) {
      state = state.copyWith(totalCount: state.totalCount - 1, remainderCount: _remaining.length);
    }
  }

  void _handleForegroundBackupError(String localAssetId, String errorMessage) {
    final currentItem = state.uploadItems[localAssetId];
    if (currentItem != null) {
      state = state.copyWith(
        uploadItems: {
          ...state.uploadItems,
          localAssetId: currentItem.copyWith(isFailed: true, error: errorMessage),
        },
      );
    } else {
      state = state.copyWith(
        uploadItems: {
          ...state.uploadItems,
          localAssetId: UploadStatus(
            taskId: localAssetId,
            filename: 'Unknown',
            progress: 0,
            fileSize: 0,
            networkSpeedAsString: '',
            isFailed: true,
            error: errorMessage,
          ),
        },
      );
    }

    _uploadSpeedManager.removeTask(localAssetId);
  }

  Future<void> startBackupWithURLSession(String userId, Future<bool> remoteSync) async {
    if (!mounted) {
      _logger.warning("Skip handleBackupResume (pre-call): notifier disposed");
      return;
    }
    _logger.info("Start background backup sequence");
    state = state.copyWith(error: BackupError.none);
    final tasks = await _backgroundUploadService.getActiveTasks(kBackupGroup);
    if (!mounted) {
      _logger.warning("Skip handleBackupResume (post-call): notifier disposed");
      return;
    }
    _logger.info("Found ${tasks.length} pending tasks");

    if (tasks.isEmpty) {
      if (!await remoteSync) {
        _logger.warning("Remote sync did not complete successfully, skipping new upload");
        return;
      }
      _logger.info("No pending tasks, starting new upload");
      return _backgroundUploadService.uploadBackupCandidates(userId);
    }

    _logger.info("Resuming upload ${tasks.length} assets");
    return _backgroundUploadService.resume();
  }
}

final backupCandidateProvider = FutureProvider.autoDispose<List<LocalAsset>>((ref) {
  final user = ref.watch(currentUserProvider);
  if (user == null) {
    return [];
  }

  return ref.read(foregroundUploadServiceProvider).getBackupCandidates(user.id, onlyHashed: false);
});

/// What could not be backed up, with the reason
final backupIssuesProvider = StreamProvider.autoDispose<List<({LocalAsset asset, BackupIssue issue})>>((ref) {
  final userId = ref.watch(currentUserProvider.select((user) => user?.id));
  return userId == null ? Stream.value(const []) : ref.watch(driftProvider).backupRepository.watchIssues(userId);
});

/// Photos that were deleted in Drime and are only on this phone now
final deletedInDrimeProvider = StreamProvider.autoDispose<List<LocalAsset>>((ref) {
  final userId = ref.watch(currentUserProvider.select((user) => user?.id));
  return userId == null
      ? Stream.value(const [])
      : ref.watch(driftProvider).backupRepository.watchDeletedInDrime(userId);
});

/// Photos that left this phone and that Drime does not have any more, although nobody deleted them in the app
final lostInDrimeProvider = FutureProvider.autoDispose<List<FreedAsset>>((ref) async {
  // (known once Drime's folders were read)
  ref.watch(syncStatusProvider.select((status) => status.isRemoteSyncing));
  final freed = ref.watch(driftProvider).freedAssetRepository;
  return DrimeService.isRunning ? freed.get(await DrimeService.instance.freed(null)) : const [];
});
