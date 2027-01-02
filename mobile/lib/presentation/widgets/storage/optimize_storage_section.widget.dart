import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/services/optimize_storage.service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/optimize_storage.provider.dart';
import 'package:immich_mobile/providers/permission.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/bytes_units.dart';

/// The smallest amounts to choose from, in megabytes, as on the iPhone
const _minimums = [100, 500, 2000, 10000];

/// The switch for Optimize Storage, what is ready, and how and from when on to be asked.
class OptimizeStorageSection extends ConsumerWidget {
  const OptimizeStorageSection({super.key});

  Future<void> _set(WidgetRef ref, bool isOn) async {
    await ref.read(settingsProvider).write(.cleanupOptimize, isOn);
    final optimize = ref.read(optimizeStorageProvider);
    if (isOn) {
      unawaited(optimize.prepare(limit: OptimizeStorage.inFront).then((_) => ref.invalidate(optimizeReadyProvider)));
    } else {
      await optimize.clear();
    }
    ref.invalidate(optimizeReadyProvider);
  }

  Future<void> _setReminder(WidgetRef ref, OptimizeReminder reminder) async {
    await ref.read(settingsProvider).write(.cleanupOptimizeReminder, reminder);
    if (reminder != OptimizeReminder.inApp) {
      await ref.read(notificationPermissionProvider.notifier).requestNotificationPermission();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(appConfigProvider.select((config) => config.cleanup));
    final ready = ref.watch(optimizeReadyProvider).valueOrNull;

    return Column(
      children: [
        SwitchListTile(
          title: Text(context.t.optimize_title),
          subtitle: Text(context.t.optimize_about),
          value: config.optimize,
          onChanged: (value) => unawaited(_set(ref, value)),
        ),
        if (config.optimize) ...[
          if (ready != null && ready.count > 0)
            ListTile(
              title: Text(context.t.optimize_review_items(count: ready.count)),
              trailing: Text(formatBytes(ready.bytes)),
              onTap: () => unawaited(
                context.pushRoute(const OptimizeReviewRoute()).then((_) => ref.invalidate(optimizeReadyProvider)),
              ),
            ),
          ListTile(
            title: Text(context.t.optimize_ask),
            trailing: DropdownButton<OptimizeReminder>(
              value: config.optimizeReminder,
              items: [
                for (final reminder in OptimizeReminder.values)
                  DropdownMenuItem(
                    value: reminder,
                    child: Text(switch (reminder) {
                      .inApp => context.t.optimize_ask_in_app,
                      .notification => context.t.optimize_ask_notification,
                      .both => context.t.optimize_ask_both,
                    }),
                  ),
              ],
              onChanged: (value) => value == null ? null : unawaited(_setReminder(ref, value)),
            ),
          ),
          ListTile(
            title: Text(context.t.optimize_minimum),
            trailing: DropdownButton<int>(
              value: config.optimizeMinimumMb,
              items: [
                for (final minimum in _minimums)
                  DropdownMenuItem(value: minimum, child: Text(formatBytes(minimum * 1000 * 1000))),
              ],
              onChanged: (value) =>
                  value == null ? null : unawaited(ref.read(settingsProvider).write(.cleanupOptimizeMinimumMb, value)),
            ),
          ),
        ],
      ],
    );
  }
}
