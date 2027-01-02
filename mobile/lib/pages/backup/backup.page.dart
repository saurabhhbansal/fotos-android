import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/drime/device_list.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/backup/backup_album_selection.page.dart';
import 'package:immich_mobile/presentation/widgets/backup/backup_toggle_button.widget.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/device.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/permission.provider.dart';
import 'package:immich_mobile/providers/sync_status.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/keep_awake.dart';
import 'package:immich_mobile/services/share_inbox.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/backup/backup_info_card.dart';
import 'package:immich_mobile/widgets/backup/backup_status_card.dart';
import 'package:immich_mobile/widgets/backup/lost_in_drime_sheet.dart';
import 'package:immich_mobile/widgets/backup/photo_access_card.dart';
import 'package:immich_mobile/widgets/common/text_dialog.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:logging/logging.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

@RoutePage()
class BackupPage extends ConsumerStatefulWidget {
  const BackupPage({super.key});

  @override
  ConsumerState<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends ConsumerState<BackupPage> {
  bool? syncSuccess;

  @override
  void initState() {
    super.initState();

    KeepAwake.set(this, isOn: true);

    final currentUser = ref.read(currentUserProvider);
    if (currentUser == null) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final backupNotifier = ref.read(backupProvider.notifier);
      final syncManager = ref.read(backgroundSyncProvider);

      await backupNotifier.getBackupStatus(currentUser.id);

      backupNotifier.updateSyncing(true);
      syncSuccess = await syncManager.syncRemote();
      backupNotifier.updateSyncing(false);

      if (mounted) {
        // other devices, and a folder that was moved, are known now
        ref.invalidate(thisDeviceProvider);
        await backupNotifier.getBackupStatus(currentUser.id);
      }
    });
  }

  @override
  void dispose() {
    KeepAwake.set(this, isOn: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = ref.watch(backupProvider.select((p) => p.error));
    final needsReconnect = ref.watch(reconnectProvider);
    final hasAccess = ref.watch(galleryPermissionNotifier).hasAccess;

    final backupNotifier = ref.watch(backupProvider.notifier);
    final backupSyncManager = ref.watch(backgroundSyncProvider);

    Future<void> startBackup() async {
      final currentUser = Store.tryGet(StoreKey.currentUser);
      if (currentUser == null) {
        return;
      }

      if (syncSuccess == null) {
        backupNotifier.updateSyncing(true);
        syncSuccess = await backupSyncManager.syncRemote();
        backupNotifier.updateSyncing(false);
      }

      await backupNotifier.getBackupStatus(currentUser.id);

      if (syncSuccess == false) {
        Logger("BackupPage").warning("Remote sync did not complete successfully, skipping backup");
        return;
      }
      await backupNotifier.startForegroundBackup(currentUser.id, isAsked: true);
    }

    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        title: Text(context.t.backup_controller_page_backup),
        leading: IconButton(
          tooltip: context.t.back,
          onPressed: () {
            unawaited(context.maybePop(true));
          },
          splashRadius: 24,
          icon: const Icon(Icons.arrow_back_ios_rounded),
        ),
        actions: [
          IconButton(
            onPressed: () {
              unawaited(context.pushRoute(const BackupOptionsRoute()));
            },
            icon: const Icon(Icons.settings_outlined),
            tooltip: context.t.backup_options,
          ),
        ],
      ),
      body: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16.0, right: 16, bottom: 32),
            child: ListView(
              children: [
                const SizedBox(height: 8),
                const ReconnectCard(),
                const PhotoAccessCard(),
                BackupStatusCard(onStart: startBackup),
                const _WaitingSharesCard(),
                const _BackupAlbumSelectionCard(),
                const _FolderCard(),
                const _RecentActivityCard(),
                // without access all of them would say 0, as if everything was done
                if (hasAccess) ...[const _TotalCard(), const _BackupCard(), const _RemainderCard()],
                const _DeletedInDrimeCard(),
                const _LostInDrimeCard(),
                const Divider(),
                BackupToggleButton(
                  onStart: () async => await startBackup(),
                  onStop: () {
                    syncSuccess = null;
                    backupNotifier.stopForegroundBackup(reason: "backup button toggled off");
                  },
                ),
                const PhoneLimitsCard(),
                switch (error) {
                  BackupError.none => const SizedBox.shrink(),
                  // the card at the top says why
                  BackupError.syncFailed when needsReconnect => const SizedBox.shrink(),
                  BackupError.syncFailed => Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      mainAxisSize: MainAxisSize.max,
                      children: [
                        Icon(Icons.warning_rounded, color: context.colorScheme.error, fill: 1),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            context.t.backup_error_sync_failed,
                            style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.error),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                },
                const _BackupFooter(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BackupFooter extends ConsumerStatefulWidget {
  const _BackupFooter();

  @override
  ConsumerState<_BackupFooter> createState() => _BackupFooterState();
}

class _BackupFooterState extends ConsumerState<_BackupFooter> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (CurrentPlatform.isAndroid && state == AppLifecycleState.resumed && mounted) {
      unawaited(ref.read(notificationPermissionProvider.notifier).getNotificationPermission());
      unawaited(ref.read(batteryOptimizationProvider.notifier).getBatteryOptimizationPermission());
    }
  }

  Future<void> showPermissionsDialog() {
    return showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(context.t.notification_permission_dialog_content),
        actions: [
          ImmichTextButton(
            labelText: context.t.cancel,
            variant: .ghost,
            expanded: false,
            onPressed: () => ContextHelper(ctx).pop(),
          ),
          ImmichTextButton(
            labelText: context.t.settings,
            variant: .ghost,
            expanded: false,
            onPressed: () {
              ContextHelper(context).pop();
              unawaited(openAppSettings());
            },
          ),
        ],
      ),
    );
  }

  Future<void> showBatteryOptimizationInfo() {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) {
        return AlertDialog(
          title: Text(context.t.backup_controller_page_background_battery_info_title),
          content: SingleChildScrollView(child: Text(context.t.backup_controller_page_background_battery_info_message)),
          actions: [
            // (somebody else's page, which asks for support)
            if (!isFromPlay)
              ImmichTextButton(
                labelText: context.t.backup_controller_page_background_battery_info_link,
                variant: .ghost,
                expanded: false,
                onPressed: () =>
                    unawaited(launchUrl(Uri.parse('https://dontkillmyapp.com'), mode: LaunchMode.externalApplication)),
              ),
            ImmichTextButton(
              labelText: context.t.backup_controller_page_background_battery_info_ok,
              variant: .ghost,
              expanded: false,
              onPressed: () => ContextHelper(ctx).pop(),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isBackupEnabled = ref.watch(appConfigProvider.select((config) => config.backup.enabled));
    final notificationStatus = ref.watch(notificationPermissionProvider);
    final batteryOptimizationStatus = ref.watch(batteryOptimizationProvider).valueOrNull;

    return Column(
      children: [
        if (CurrentPlatform.isAndroid && isBackupEnabled) ...[
          if (notificationStatus != PermissionStatus.granted)
            TextButton.icon(
              iconAlignment: .end,
              icon: Icon(Icons.open_in_new_outlined, color: context.colorScheme.onSurfaceSecondary),
              label: Text(
                context.t.notification_backup_reliability,
                textAlign: TextAlign.left,
                style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
              ),
              onPressed: () {
                unawaited(
                  ref.read(notificationPermissionProvider.notifier).requestNotificationPermission().then((p) {
                    if (p == PermissionStatus.permanentlyDenied) {
                      unawaited(showPermissionsDialog());
                    }
                  }),
                );
              },
            ),
          if (notificationStatus != PermissionStatus.granted && batteryOptimizationStatus != PermissionStatus.granted)
            const Divider(indent: 32, endIndent: 32),
          if (batteryOptimizationStatus != PermissionStatus.granted)
            TextButton.icon(
              iconAlignment: .end,
              icon: Icon(Icons.open_in_new_outlined, color: context.colorScheme.onSurfaceSecondary),
              label: Text(
                context.t.battery_optimization_backup_reliability,
                textAlign: TextAlign.left,
                style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
              ),
              onPressed: () => unawaited(showBatteryOptimizationInfo()),
            ),
        ],
        TextButton.icon(
          icon: const Icon(Icons.info_outline_rounded),
          onPressed: () => context.pushRoute(const UploadDetailRoute()),
          label: Text(context.t.view_details),
        ),
      ],
    );
  }
}

/// The name of this phone in the library, and where in Drime its photos go
class _FolderCard extends ConsumerWidget {
  const _FolderCard();

  Future<void> _rename(BuildContext context, WidgetRef ref, String old) async {
    final name = await askForText(context, title: context.t.device_name, text: old);
    if (name == null || name == old) {
      return;
    }
    try {
      await DrimeService.instance.device('rename', {'name': name});
      ref.invalidate(thisDeviceProvider);
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to rename this device');
    }
  }

  static String _sortName(Translations t, BackupFolders sort) => switch (sort) {
    BackupFolders.album => t.backup_sort_album,
    BackupFolders.month => t.backup_sort_month,
    BackupFolders.none => t.backup_sort_none,
  };

  Future<void> _sort(BuildContext context, WidgetRef ref, BackupFolders old) async {
    final t = context.t;
    final sort = await showDialog<BackupFolders>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(t.backup_sort),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(t.backup_sort_description, style: context.textTheme.bodySmall),
          ),
          for (final choice in BackupFolders.values)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(_sortName(t, choice)),
              trailing: choice == old ? Icon(Icons.check_rounded, color: context.primaryColor) : null,
              selected: choice == old,
              onTap: () => Navigator.of(context).pop(choice),
            ),
        ],
      ),
    );
    if (sort == null || sort == old) {
      return;
    }
    try {
      await DrimeService.instance.device('sort', {'sort': sort.name});
      ref.invalidate(thisDeviceProvider);
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to change how the backup is sorted');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    final device = ref.watch(thisDeviceProvider).valueOrNull;
    if (device == null) {
      return const SizedBox.shrink();
    }
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(20)),
        side: BorderSide(color: context.colorScheme.outlineVariant, width: 1),
      ),
      elevation: 0,
      clipBehavior: .antiAlias,
      child: Column(
        children: [
          ListTile(
            title: Text(t.device_name, style: context.textTheme.titleMedium),
            subtitle: Text(device.name, style: context.textTheme.bodyMedium),
            leading: Icon(Icons.smartphone_rounded, color: context.primaryColor),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => unawaited(_rename(context, ref, device.name)),
          ),
          if (device.library case final library?)
            ListTile(
              title: Text(t.library$, style: context.textTheme.titleMedium),
              subtitle: Text(library, style: context.textTheme.bodyMedium),
              leading: Icon(Icons.photo_library_outlined, color: context.primaryColor),
            ),
          ListTile(
            title: Text(t.backup_folder_in_drime, style: context.textTheme.titleMedium),
            subtitle: Text(device.path, style: context.textTheme.bodyMedium),
            leading: Icon(Icons.folder_outlined, color: context.primaryColor),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => unawaited(context.pushRoute(const BackupFolderRoute())),
          ),
          ListTile(
            title: Text(t.backup_sort, style: context.textTheme.titleMedium),
            subtitle: Text(_sortName(t, device.sort), style: context.textTheme.bodyMedium),
            leading: Icon(Icons.calendar_view_month_rounded, color: context.primaryColor),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => unawaited(_sort(context, ref, device.sort)),
          ),
          if (device.isMissing)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                t.backup_folder_missing,
                style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.error),
              ),
            ),
          if (device.others.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Align(
                alignment: .centerLeft,
                child: Text(
                  t.device_others(names: device.others.map((other) => other.name).join(', ')),
                  style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WaitingSharesCard extends ConsumerWidget {
  const _WaitingSharesCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waiting = ref.watch(waitingSharesProvider);
    if (waiting == 0) {
      return const SizedBox.shrink();
    }
    return Card.filled(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: const Icon(Icons.move_to_inbox_outlined),
        title: Text(context.t.shared_files_waiting(count: waiting)),
        subtitle: Text(context.t.shared_files_waiting_description),
      ),
    );
  }
}

class _BackupAlbumSelectionCard extends ConsumerWidget {
  const _BackupAlbumSelectionCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(backupScopeProvider);
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(20)),
        side: BorderSide(color: context.colorScheme.outlineVariant, width: 1),
      ),
      elevation: 0,
      borderOnForeground: false,
      child: ListTile(
        minVerticalPadding: 18,
        title: Text(context.t.backup_scope_title, style: context.textTheme.titleMedium),
        subtitle: Text(
          scope.summary(context.t),
          style: context.textTheme.labelLarge?.copyWith(color: context.primaryColor),
        ),
        trailing: ElevatedButton(
          onPressed: () => unawaited(context.pushRoute(const BackupAlbumSelectionRoute())),
          child: Text(context.t.select, style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
      ),
    );
  }
}

class _TotalCard extends ConsumerWidget {
  const _TotalCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final totalCount = ref.watch(backupProvider.select((p) => p.totalCount));

    return BackupInfoCard(
      title: context.t.total,
      subtitle: context.t.backup_controller_page_total_sub,
      info: totalCount.toString(),
    );
  }
}

class _BackupCard extends ConsumerWidget {
  const _BackupCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final backupCount = ref.watch(backupProvider.select((p) => p.backupCount));
    final syncStatus = ref.watch(syncStatusProvider);

    return BackupInfoCard(
      title: context.t.backup_controller_page_backup,
      subtitle: context.t.backup_controller_page_backup_sub,
      info: backupCount.toString(),
      isLoading: syncStatus.isRemoteSyncing,
    );
  }
}

class _RemainderCard extends ConsumerWidget {
  const _RemainderCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remainderCount = ref.watch(backupProvider.select((p) => p.remainderCount));
    final syncStatus = ref.watch(syncStatusProvider);

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(20)),
        side: BorderSide(color: context.colorScheme.outlineVariant, width: 1),
      ),
      elevation: 0,
      borderOnForeground: false,
      child: Column(
        children: [
          ListTile(
            minVerticalPadding: 18,
            isThreeLine: true,
            title: Text(context.t.backup_controller_page_remainder, style: context.textTheme.titleMedium),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4.0, right: 18.0),
              child: Text(
                context.t.backup_controller_page_remainder_sub,
                style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
              ),
            ),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  children: [
                    Text(
                      remainderCount.toString(),
                      style: context.textTheme.titleLarge?.copyWith(
                        color: context.colorScheme.onSurface.withAlpha(syncStatus.isRemoteSyncing ? 50 : 255),
                        fontFeatures: [const FontFeature.tabularFigures()],
                      ),
                    ),
                    if (syncStatus.isRemoteSyncing)
                      Positioned.fill(
                        child: Align(
                          alignment: Alignment.center,
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: context.colorScheme.onSurface.withAlpha(150),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                Text(
                  context.t.backup_info_card_assets,
                  style: context.textTheme.labelLarge?.copyWith(
                    color: context.colorScheme.onSurface.withAlpha(syncStatus.isRemoteSyncing ? 50 : 255),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 0),
          const _PreparingStatus(),
          const Divider(height: 0),

          ListTile(
            enableFeedback: true,
            visualDensity: VisualDensity.compact,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 0.0),
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.only(bottomLeft: Radius.circular(20), bottomRight: Radius.circular(20)),
            ),
            onTap: () => context.pushRoute(const BackupAssetDetailRoute()),
            title: Text(
              context.t.view_details,
              style: context.textTheme.labelLarge?.copyWith(color: context.colorScheme.onSurface.withAlpha(200)),
            ),
            trailing: Icon(Icons.arrow_forward_ios, size: 16, color: context.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// Takes no space while there are none.
class _DeletedInDrimeCard extends ConsumerWidget {
  const _DeletedInDrimeCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final deleted = ref.watch(deletedInDrimeProvider).value ?? const [];
    // (while Drime's list is read, everything can seem to be gone)
    if (deleted.isEmpty || ref.watch(syncStatusProvider.select((status) => status.isRemoteSyncing))) {
      return const SizedBox.shrink();
    }
    return BackupInfoCard(
      title: context.t.deleted_in_drime,
      subtitle: context.t.deleted_in_drime_description,
      info: '${deleted.length}',
      onTap: () => context.pushRoute(const DeletedInDrimeRoute()),
    );
  }
}

/// To what was done while the app was closed
class _RecentActivityCard extends StatelessWidget {
  const _RecentActivityCard();

  @override
  Widget build(BuildContext context) => Card(
    shape: RoundedRectangleBorder(
      borderRadius: const BorderRadius.all(Radius.circular(20)),
      side: BorderSide(color: context.colorScheme.outlineVariant, width: 1),
    ),
    elevation: 0,
    clipBehavior: .antiAlias,
    child: ListTile(
      title: Text(context.t.backup_activity, style: context.textTheme.titleMedium),
      leading: Icon(Icons.history, color: context.primaryColor),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => unawaited(context.pushRoute(const BackgroundActivityRoute())),
    ),
  );
}

/// Photos that left this phone and are gone from Drime too. Takes no space while there are none.
class _LostInDrimeCard extends ConsumerWidget {
  const _LostInDrimeCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lost = ref.watch(lostInDrimeProvider).value ?? const [];
    return lost.isEmpty
        ? const SizedBox.shrink()
        : BackupInfoCard(
            title: context.t.lost_in_drime,
            subtitle: context.t.lost_in_drime_description,
            info: '${lost.length}',
            onTap: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              useSafeArea: true,
              builder: (_) => LostInDrimeSheet(lost: lost),
            ),
          );
  }
}

class _PreparingStatus extends ConsumerStatefulWidget {
  const _PreparingStatus();

  @override
  _PreparingStatusState createState() => _PreparingStatusState();
}

class _PreparingStatusState extends ConsumerState {
  Timer? _pollingTimer;

  @override
  void dispose() {
    _pollingTimer?.cancel();
    super.dispose();
  }

  void _startPollingIfNeeded() {
    if (_pollingTimer != null) {
      return;
    }

    _pollingTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
      final currentUser = ref.read(currentUserProvider);
      if (currentUser != null && mounted) {
        await ref.read(backupProvider.notifier).getBackupStatus(currentUser.id);
        if (!context.mounted) {
          timer.cancel();
          _pollingTimer = null;
          return;
        }

        // Stop polling if processing count reaches 0
        final updatedProcessingCount = ref.read(backupProvider.select((p) => p.processingCount));
        if (updatedProcessingCount == 0) {
          timer.cancel();
          _pollingTimer = null;
        }
      } else {
        timer.cancel();
        _pollingTimer = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final syncStatus = ref.watch(syncStatusProvider);
    final remainderCount = ref.watch(backupProvider.select((p) => p.remainderCount));
    final processingCount = ref.watch(backupProvider.select((p) => p.processingCount));
    final readyForUploadCount = remainderCount - processingCount;

    ref.listen<int>(backupProvider.select((p) => p.processingCount), (previous, next) {
      if (next > 0 && _pollingTimer == null) {
        _startPollingIfNeeded();
      } else if (next == 0 && _pollingTimer != null) {
        _pollingTimer?.cancel();
        _pollingTimer = null;
      }
    });

    if (!syncStatus.isHashing) {
      return const SizedBox.shrink();
    }

    return Row(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(left: 1.0),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8),
              decoration: BoxDecoration(
                color: context.colorScheme.surfaceContainerHigh.withValues(alpha: 0.5),
                shape: BoxShape.rectangle,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        context.t.preparing,
                        style: context.textTheme.labelLarge?.copyWith(
                          color: context.colorScheme.onSurface.withAlpha(200),
                        ),
                      ),
                      const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 1.5)),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    processingCount.toString(),
                    style: context.textTheme.titleMedium?.copyWith(
                      color: context.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [const FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8),
            decoration: BoxDecoration(color: context.colorScheme.primary.withValues(alpha: 0.1)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  context.t.ready_for_upload,
                  style: context.textTheme.labelLarge?.copyWith(color: context.colorScheme.onSurface.withAlpha(200)),
                ),
                const SizedBox(height: 2),
                Text(
                  readyForUploadCount.toString(),
                  style: context.textTheme.titleMedium?.copyWith(
                    color: context.primaryColor,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [const FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
