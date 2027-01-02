import 'dart:convert';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/backup.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/widget.repository.dart';
import 'package:immich_mobile/services/backup_gate.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

/// The names are read by `BackupGlance.kt`.
enum GlanceState { upToDate, working, waiting, problem, off }

/// Why the backup waits, or why it is off
enum GlanceReason { wifi, charger, connection, paused, signIn, nothingChosen }

final backupGlanceProvider = Provider(
  (ref) => BackupGlance(
    ref.watch(driftProvider).backupRepository,
    ref.watch(widgetRepositoryProvider),
    directory: getApplicationSupportDirectory,
    capabilities: () => ref.read(connectivityApiProvider).getCapabilities(),
    isCharging: BackgroundWorkerFgHostApi().isCharging,
    needsSignIn: () async =>
        DrimeService.isRunning && (await DrimeService.instance.call('state'))['needsReconnect'] == true,
  ),
);

/// Tells the widget "Backup" how the backup stands, as `WorkStatus.publish` of the iPhone app does. It holds numbers only:
/// anybody can see a home screen.
class BackupGlance {
  final BackupRepository _backups;
  final WidgetRepository _widgets;
  final Future<Directory> Function() _directory;
  final Future<List<NetworkCapability>> Function() _capabilities;
  final Future<bool> Function() _isCharging;

  /// Whether Drime has ended the sign-in
  final Future<bool> Function() _needsSignIn;

  const BackupGlance(
    this._backups,
    this._widgets, {
    required this._directory,
    required this._capabilities,
    required this._isCharging,
    required this._needsSignIn,
  });

  /// (not in the folder "widget": `WidgetFeeder` clears that one)
  Future<File> get _file async => File('${(await _directory()).path}/backup-status.json');

  /// [isWorking]: photos are being sent now. [isChecked]: the backup has just looked for new photos and is done.
  /// Never fails.
  Future<void> tell({bool isWorking = false, bool isChecked = false}) async {
    try {
      final file = await _file;
      final user = Store.tryGet(StoreKey.currentUser);
      if (user == null) {
        return await clear();
      }
      final before = await _read(file);
      final now = DateTime.now().millisecondsSinceEpoch;
      final (total: _, :remainder, processing: _) = await _backups.getAllCounts(user.id);
      final (state, reason) = await _state(remainder, isWorking: isWorking);
      final glance = {
        'state': state.name,
        'reason': ?reason?.name,
        'left': remainder,
        'saved': await _backups.countInDrime(user.id),
        'checked': isChecked ? now : before['checked'],
      };
      // (while it works the time tells whether that still holds)
      final isSame = [for (final key in glance.keys) glance[key] == before[key]].every((same) => same);
      if (isSame && before['reason'] == glance['reason'] && !isWorking) {
        return;
      }
      final partial = File('${file.path}.new');
      await partial.writeAsString(jsonEncode({...glance, 'told': now}), flush: true);
      await partial.rename(file.path);
      await _refresh();
    } catch (error, stack) {
      Logger('BackupGlance').warning('The backup widget could not be updated', error, stack);
    }
  }

  Future<(GlanceState, GlanceReason?)> _state(int left, {required bool isWorking}) async {
    final backup = SettingsRepository.instance.appConfig.backup;
    if (!backup.enabled) {
      return (GlanceState.off, null);
    }
    if (!await _backups.hasSelection()) {
      return (GlanceState.off, GlanceReason.nothingChosen);
    }
    if (await _needsSignIn()) {
      return (GlanceState.problem, GlanceReason.signIn);
    }
    if (left == 0) {
      return (GlanceState.upToDate, null);
    }
    if (isWorking) {
      return (GlanceState.working, null);
    }
    if (BackupGate.isPaused) {
      return (GlanceState.waiting, GlanceReason.paused);
    }
    final network = await _capabilities();
    if (network.isEmpty) {
      return (GlanceState.waiting, GlanceReason.connection);
    }
    final needsWiFi = !backup.useCellularForPhotos || !backup.useCellularForVideos;
    if (!network.isUnmetered && (needsWiFi || network.isSavingData)) {
      return (GlanceState.waiting, GlanceReason.wifi);
    }
    if (backup.requireCharging && !await _isCharging()) {
      return (GlanceState.waiting, GlanceReason.charger);
    }
    return (GlanceState.waiting, null);
  }

  static Future<Map<String, dynamic>> _read(File file) async {
    try {
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }

  /// After signing out
  Future<void> clear() async {
    final file = await _file;
    if (file.existsSync()) {
      await file.delete();
      await _refresh();
    }
  }

  Future<void> _refresh() => _widgets.refresh(kBackupWidget.$1, kBackupWidget.$2);
}
