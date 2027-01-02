import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/action_buttons/base_action_button.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/motion_playback.provider.dart';

class MotionPhotoActionButton extends ConsumerWidget {
  const MotionPhotoActionButton({super.key, this.iconOnly = false, this.menuItem = false});

  final bool iconOnly;
  final bool menuItem;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPlaying = ref.watch(motionPlaybackProvider) != null;

    return BaseActionButton(
      iconData: isPlaying ? Icons.motion_photos_pause_outlined : Icons.play_circle_outline_rounded,
      label: context.t.play_motion_photo,
      onPressed: () => ref.read(motionPlaybackProvider.notifier).state = isPlaying ? null : MotionPlayback.started,
      iconOnly: iconOnly,
      menuItem: menuItem,
    );
  }
}
