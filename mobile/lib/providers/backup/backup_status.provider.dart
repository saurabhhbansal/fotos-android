import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/backup/phone_watch.provider.dart';
import 'package:immich_mobile/providers/backup/photo_access.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/services/backup_gate.dart';

enum BackupStanding { off, signIn, paused, running, stopped, nothingChosen, unsure, done, waiting }

/// [wait]: what a backup that is [BackupStanding.waiting] waits for; null: only for its next turn
typedef BackupStatus = ({BackupStanding standing, BackupWait? wait, bool isSavingData});

/// How the backup stands, in the order of the iPhone app (`BackupHeader.status`)
BackupStanding standingOf({
  required bool isEnabled,
  required bool needsSignIn,
  required bool isPaused,
  required bool isRunning,
  required bool hasStopped,
  required bool isNothingChosen,
  required bool isUnsure,
  required int left,
}) => switch (null) {
  _ when needsSignIn => .signIn,
  _ when !isEnabled => .off,
  _ when isPaused => .paused,
  _ when isRunning => .running,
  _ when hasStopped => .stopped,
  _ when isNothingChosen => .nothingChosen,
  _ when isUnsure => .unsure,
  _ when left == 0 => .done,
  _ => .waiting,
};

final backupStatusProvider = FutureProvider.autoDispose<BackupStatus>((ref) async {
  ref.watch(phoneChangesProvider);
  final config = ref.watch(appConfigProvider.select((config) => config.backup));
  final scope = ref.watch(backupScopeProvider);
  final needsSignIn = ref.watch(reconnectProvider);
  final gate = ref.watch(backupGateProvider);
  if (ref.exists(restoreProvider)) {
    ref.watch(isRestoreBusyProvider);
  }
  final phone = ref.watch(connectivityApiProvider);
  final (isRunning, stopped, left) = ref.watch(
    backupProvider.select((state) => (state.isRunning, state.stopped, state.remainderCount)),
  );
  final isUnsure = await ref.watch(isScopeUnsureProvider.future);
  final standing = standingOf(
    isEnabled: config.enabled,
    needsSignIn: needsSignIn,
    isPaused: BackupGate.isPaused,
    isRunning: isRunning,
    hasStopped: stopped != null,
    isNothingChosen: scope.isEmpty,
    isUnsure: isUnsure,
    left: left,
  );
  if (standing != .waiting) {
    return (standing: standing, wait: null, isSavingData: false);
  }
  final network = await phone.getCapabilities();
  final isHeld =
      !network.isUnmetered && (network.isSavingData || !config.useCellularForPhotos || !config.useCellularForVideos);
  return (
    standing: standing,
    wait: await gate.waitsFor() ?? (isHeld ? BackupWait.wifi : null),
    isSavingData: network.isSavingData,
  );
});

/// What Android does to save battery, and holds the backup back with
final phoneLimitsProvider = FutureProvider.autoDispose<PhoneLimits>((ref) {
  ref.watch(phoneChangesProvider);
  return ref.watch(connectivityApiProvider).getLimits();
});
