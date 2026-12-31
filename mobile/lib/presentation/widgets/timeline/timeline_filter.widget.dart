import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.state.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline_filter.provider.dart';

extension TimelineFilterLook on TimelineFilter {
  String title(BuildContext context) => switch (this) {
    .all => context.t.all_items,
    .favorites => context.t.favorites,
    .edited => context.t.edited,
    .capturedByMe => context.t.captured_by_me,
    .notInAlbum => context.t.search_filter_display_option_not_in_album,
    .photos => context.t.photos,
    .videos => context.t.videos,
    .screenshots => context.t.screenshots,
    .livePhotos => context.t.live_photos,
    .portrait => context.t.kind_portrait,
  };

  IconData get icon => switch (this) {
    .all => Icons.photo_library_outlined,
    .favorites => Icons.favorite_border_rounded,
    .edited => Icons.tune_rounded,
    .capturedByMe => Icons.photo_camera_outlined,
    .notInAlbum => Icons.photo_album_outlined,
    .photos => Icons.image_outlined,
    .videos => Icons.videocam_outlined,
    .screenshots => Icons.screenshot_outlined,
    .livePhotos => Icons.motion_photos_on_outlined,
    .portrait => Icons.person_outline_rounded,
  };
}

/// The filters of All Photos, in the app bar. It is filled while one is on.
class TimelineFilterButton extends ConsumerWidget {
  const TimelineFilterButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:filter, :showScreenshots) = ref.watch(timelineFilterProvider);
    final isOn = filter != .all || !showScreenshots;

    Widget entry(TimelineFilter choice) => MenuItemButton(
      leadingIcon: Icon(choice.icon),
      trailingIcon: choice == filter ? const Icon(Icons.check_rounded) : null,
      onPressed: () => ref.read(settingsProvider).write(.timelineFilter, choice),
      child: Text(choice.title(context)),
    );

    return MenuAnchor(
      menuChildren: [
        for (final choice in TimelineFilter.main) entry(choice),
        const Divider(),
        for (final choice in TimelineFilter.media) entry(choice),
        const Divider(),
        CheckboxMenuButton(
          value: showScreenshots,
          onChanged: (isShown) => ref.read(settingsProvider).write(.timelineShowScreenshots, isShown ?? true),
          child: Text(context.t.show_screenshots),
        ),
      ],
      builder: (context, menu, _) => IconButton(
        tooltip: context.t.filter,
        isSelected: isOn,
        icon: const Icon(Icons.filter_list_rounded),
        selectedIcon: DecoratedBox(
          decoration: BoxDecoration(color: context.primaryColor, shape: BoxShape.circle),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(Icons.filter_list_rounded, size: 20, color: context.colorScheme.onPrimary),
          ),
        ),
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}

/// Says above the photos which filter is on, and takes it off.
class TimelineFilterBar extends ConsumerWidget {
  const TimelineFilterBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(timelineKindsProvider);
    final filter = ref.watch(timelineFilterProvider.select((state) => state.filter));
    if (filter == .all) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InputChip(
            avatar: Icon(filter.icon),
            label: Text(filter.title(context)),
            selected: true,
            showCheckmark: false,
            onDeleted: () => ref.read(settingsProvider).write(.timelineFilter, TimelineFilter.all),
            deleteButtonTooltipMessage: context.t.clear,
          ),
          const _NothingFits(),
        ],
      ),
    );
  }
}

class _NothingFits extends ConsumerWidget {
  const _NothingFits();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isEmpty = ref.watch(timelineSegmentProvider.select((segments) => segments.value?.isEmpty ?? false));
    return isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 48),
            child: Center(child: Text(context.t.filter_no_photos)),
          )
        : const SizedBox.shrink();
  }
}
