import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/utils/background_sync.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_hearts.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/sync_status.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';

final backgroundSyncProvider = Provider<BackgroundSyncManager>((ref) {
  final syncStatusNotifier = ref.read(syncStatusProvider.notifier);

  final manager = BackgroundSyncManager(
    onRemoteSyncStart: () {
      syncStatusNotifier.startRemoteSync();
      // ignore: dispose-provided-instances
      final backupNotifier = ref.read(backupProvider.notifier);
      if (backupNotifier.mounted) {
        backupNotifier.updateError(BackupError.none);
      }
    },
    onRemoteSyncComplete: (isSuccess) {
      syncStatusNotifier.completeRemoteSync();
      if (DrimeService.isRunning) {
        unawaited(ref.read(reconnectProvider.notifier).refresh());
      }
      // ignore: dispose-provided-instances
      final backupNotifier = ref.read(backupProvider.notifier);
      if (backupNotifier.mounted) {
        backupNotifier.updateError(isSuccess == true ? BackupError.none : BackupError.syncFailed);
        // only now does the database know what was just uploaded: the number left is counted again (#37)
        final userId = ref.read(currentUserProvider)?.id;
        if (isSuccess == true && userId != null) {
          backupNotifier.readDrime();
          unawaited(backupNotifier.getBackupStatus(userId));
        }
      }
    },
    onRemoteSyncError: syncStatusNotifier.errorRemoteSync,
    onLocalSyncStart: syncStatusNotifier.startLocalSync,
    onLocalSyncComplete: syncStatusNotifier.completeLocalSync,
    onLocalSyncError: syncStatusNotifier.errorLocalSync,
    onHashingStart: syncStatusNotifier.startHashJob,
    onHashingComplete: () {
      syncStatusNotifier.completeHashJob();
      // now the photos of this phone are known: their hearts are compared with the library
      if (DrimeService.isRunning) {
        unawaited(ref.read(phoneHeartsProvider).look());
      }
    },
    onHashingError: syncStatusNotifier.errorHashJob,
    onCloudIdSyncStart: syncStatusNotifier.startCloudIdSync,
    onCloudIdSyncComplete: syncStatusNotifier.completeCloudIdSync,
    onCloudIdSyncError: syncStatusNotifier.errorCloudIdSync,
  );
  ref.onDispose(manager.cancel);
  return manager;
});

/// After photos came into Drime: those that waited for an album join it, and phone folders fill the albums made for them.
final syncAlbumsProvider = Provider<Future<void> Function()>(
  (ref) => () async {
    if (ref.read(appConfigProvider).backup.syncAlbums ||
        await ref.read(driftProvider).remoteAlbumRepository.hasWishes()) {
      await ref.read(backgroundSyncProvider).syncLinkedAlbum();
    }
  },
);
