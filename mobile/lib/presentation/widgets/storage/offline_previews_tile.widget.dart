import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/offline_previews.provider.dart';
import 'package:immich_mobile/utils/bytes_units.dart';

/// The switch for the small previews of photos that are only in Drime: how many are kept, how much room they take, and
/// the choice to remove them.
class OfflinePreviewsTile extends ConsumerWidget {
  const OfflinePreviewsTile({super.key});

  Future<void> _set(WidgetRef ref, bool isOn) async {
    await ref.read(settingsProvider).write(.cleanupOfflinePreviews, isOn);
    if (isOn) {
      unawaited(ref.read(offlinePreviewsProvider).run());
    }
    ref.invalidate(offlinePreviewStateProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOn = ref.watch(appConfigProvider.select((config) => config.cleanup.offlinePreviews));
    final state = ref.watch(offlinePreviewStateProvider).valueOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          title: Text(context.t.offline_previews_title),
          subtitle: Text(
            [
              context.t.offline_previews_about,
              if (state != null)
                context.t.offline_previews_state(
                  stored: state.stored,
                  total: state.total,
                  space: formatBytes(state.bytes),
                ),
            ].join('\n'),
          ),
          value: isOn,
          onChanged: (value) => unawaited(_set(ref, value)),
        ),
        if (!isOn && (state?.bytes ?? 0) > 0)
          TextButton(
            onPressed: () async {
              await DrimeService.instance.clearOfflinePictures();
              ref.invalidate(offlinePreviewStateProvider);
            },
            child: Text(context.t.offline_previews_remove),
          ),
      ],
    );
  }
}
