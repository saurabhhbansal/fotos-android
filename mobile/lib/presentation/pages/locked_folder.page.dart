import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/bottom_sheet/locked_folder_bottom_sheet.widget.dart';
import 'package:immich_mobile/presentation/widgets/hidden_on_phone_banner.widget.dart';
import 'package:immich_mobile/presentation/widgets/locked_view.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';
import 'package:logging/logging.dart';

@RoutePage()
class LockedFolderPage extends ConsumerStatefulWidget {
  const LockedFolderPage({super.key});

  @override
  ConsumerState<LockedFolderPage> createState() => _LockedFolderPageState();
}

class _LockedFolderPageState extends ConsumerState<LockedFolderPage> {
  static final _log = Logger('LockedFolderPage');

  @override
  void initState() {
    super.initState();
    unawaited(_finishHiding());
  }

  /// Photos of this folder that are still in the phone's gallery are tried again.
  Future<void> _finishHiding() async {
    try {
      await (await ref.read(hideFinisherProvider.future))?.resume(isOpened: true);
    } catch (error, stack) {
      _log.warning('Hidden photos on this phone could not be looked at', error, stack);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        timelineServiceProvider.overrideWith((ref) {
          final user = ref.watch(currentUserProvider);
          if (user == null) {
            throw Exception('User must be logged in to access locked folder');
          }

          final timelineService = ref.watch(timelineFactoryProvider).lockedFolder(user.id);
          ref.onDispose(timelineService.dispose);
          return timelineService;
        }),
      ],
      child: LockedView(
        child: Timeline(
          topSliverWidget: const SliverMainAxisGroup(slivers: [_UnreadableList(), HiddenOnPhoneBanner()]),
          appBar: MesmerizingSliverAppBar(title: context.t.locked_folder),
          bottomSheet: const LockedFolderBottomSheet(),
        ),
      ),
    );
  }
}

final _isListBrokenProvider = FutureProvider.autoDispose<bool>(
  (ref) async => DrimeService.isRunning && (await DrimeService.instance.call('state'))['hiddenBroken'] == true,
);

/// Says that the list of hidden photos in Drime can't be read.
class _UnreadableList extends ConsumerWidget {
  const _UnreadableList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isBroken = ref.watch(_isListBrokenProvider).value ?? false;
    return SliverToBoxAdapter(
      child: isBroken
          ? Card.filled(
              color: context.colorScheme.errorContainer,
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(context.t.hidden_list_unreadable, style: context.textTheme.bodyMedium),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}
