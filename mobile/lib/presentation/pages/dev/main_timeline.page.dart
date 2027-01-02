import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_lane.widget.dart';
import 'package:immich_mobile/presentation/widgets/storage/optimize_card.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline_filter.widget.dart';
import 'package:immich_mobile/presentation/widgets/whats_new/whats_new_sheet.widget.dart';
import 'package:immich_mobile/providers/infrastructure/timeline_filter.provider.dart';
import 'package:immich_mobile/providers/whats_new.provider.dart';
import 'package:immich_mobile/widgets/common/immich_sliver_app_bar.dart';

@RoutePage()
class MainTimelinePage extends ConsumerStatefulWidget {
  const MainTimelinePage({super.key});

  @override
  ConsumerState<MainTimelinePage> createState() => _MainTimelinePageState();
}

class _MainTimelinePageState extends ConsumerState<MainTimelinePage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        return;
      }
      final news = await ref.read(whatsNewServiceProvider).takeDue();
      if (news == null || !mounted) {
        return;
      }

      await showWhatsNewSheet(context, news);
    });
  }

  @override
  Widget build(BuildContext context) {
    final isFiltered = ref.watch(timelineFilterProvider.select((state) => state.filter != TimelineFilter.all));
    return Timeline(
      appBar: const ImmichSliverAppBar(floating: true, pinned: false, snap: false, actions: [TimelineFilterButton()]),
      topSliverWidget: SliverToBoxAdapter(
        child: Column(children: [const TimelineFilterBar(), const OptimizeCard(), if (!isFiltered) const MemoryLane()]),
      ),
      showStorageIndicator: true,
    );
  }
}
