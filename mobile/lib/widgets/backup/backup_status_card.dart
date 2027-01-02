import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/backup/backup_status.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/services/backup_gate.dart';
import 'package:intl/intl.dart';

/// On top of the Backup page: how the backup stands, what it waits for, and the way to hold it or to start it.
class BackupStatusCard extends ConsumerWidget {
  /// Starts at once, also with what failed before and would be tried again later
  final Future<void> Function() onStart;

  const BackupStatusCard({super.key, required this.onStart});

  static (IconData, Color) _look(BackupStanding standing, ColorScheme colors) => switch (standing) {
    .off => (Icons.cloud_off_outlined, colors.onSurfaceVariant),
    .paused => (Icons.pause_circle_outline_rounded, colors.onSurfaceVariant),
    .running => (Icons.cloud_upload_outlined, colors.primary),
    .done => (Icons.cloud_done_outlined, colors.primary),
    .signIn || .stopped || .unsure => (Icons.error_outline_rounded, colors.error),
    .waiting || .nothingChosen => (Icons.schedule_rounded, colors.tertiary),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    final status = ref.watch(backupStatusProvider).valueOrNull;
    // (without access the card above says so)
    if (status == null || status.standing == .signIn || !ref.watch(galleryPermissionNotifier).hasAccess) {
      return const SizedBox.shrink();
    }
    final backup = ref.watch(backupProvider.notifier);
    final (left, stopped) = ref.watch(backupProvider.select((state) => (state.remainderCount, state.stopped)));
    final failed = ref.watch(backupIssuesProvider).valueOrNull?.length ?? 0;
    final until = ref.watch(appConfigProvider.select((config) => config.backup.pausedUntil));
    final (title, detail) = switch (status.standing) {
      .off || .signIn => (t.backup_is_off, t.backup_is_off_description),
      .paused => (
        t.backup_paused,
        until == null ? '' : t.backup_paused_until(date: DateFormat.EEEE().add_jm().format(until.toLocal())),
      ),
      .running => (left == 0 ? t.backup_checking : t.backup_working(count: left), ''),
      .stopped => (t.backup_stopped, stopped ?? ''),
      .nothingChosen => (t.backup_scope_nothing, t.backup_scope_empty),
      .unsure => (t.backup_left(count: left), t.backup_wait_unsure),
      .done => (ref.watch(backupScopeProvider).limits ? t.backup_all_done_chosen : t.backup_all_done, ''),
      .waiting => (
        t.backup_left(count: left),
        switch (status.wait) {
          .restore => t.backup_wait_restore,
          .connection => t.backup_wait_connection,
          .charger => t.backup_wait_charger,
          .wifi => status.isSavingData ? t.backup_wait_data_saver : t.backup_wait_wifi,
          .paused || null => failed > 0 ? t.backup_failed_items(count: failed) : t.backup_wait_next,
        },
      ),
    };
    final (icon, color) = _look(status.standing, context.colorScheme);
    return Card.filled(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 32),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(title, style: context.textTheme.titleMedium),
                      if (detail.isNotEmpty) Text(detail, style: context.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: .centerRight,
              child: switch (status.standing) {
                .paused => FilledButton.tonal(
                  onPressed: () => unawaited(backup.resume().then((_) => onStart())),
                  child: Text(t.resume),
                ),
                .running => TextButton(onPressed: () => unawaited(backup.pause()), child: Text(t.backup_pause_day)),
                .stopped || .waiting when status.wait == null || status.wait == BackupWait.wifi => FilledButton.tonal(
                  onPressed: () => unawaited(onStart()),
                  child: Text(t.backup_now),
                ),
                _ => const SizedBox.shrink(),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// What Android holds the backup back with. Takes no space otherwise.
class PhoneLimitsCard extends ConsumerWidget {
  const PhoneLimitsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final limits = ref.watch(phoneLimitsProvider).valueOrNull;
    final t = context.t;
    Widget line(IconData icon, String title, String detail) =>
        ListTile(leading: Icon(icon), title: Text(title), subtitle: Text(detail));
    return Column(
      children: [
        if (limits?.isPowerSaving ?? false)
          line(Icons.battery_saver_rounded, t.backup_limit_power, t.backup_limit_power_description),
        if (limits?.isBackgroundRestricted ?? false)
          line(Icons.block_rounded, t.backup_limit_background, t.backup_limit_background_description),
      ],
    );
  }
}
