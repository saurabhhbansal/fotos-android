import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/followed_timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/people_groups.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/text_dialog.dart';

/// The photos that show all people of a group
@RoutePage()
class PeopleGroupPage extends ConsumerWidget {
  final List<String> people;

  const PeopleGroupPage({super.key, required this.people});

  Future<void> _rename(BuildContext context, WidgetRef ref, String? before) async {
    final groups = ref.read(peopleGroupsProvider.notifier);
    final name = await askForText(context, title: context.t.rename_group, text: before ?? '');
    if (name == null) {
      return;
    }
    try {
      await groups.make(people, name: name);
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to rename a group of people');
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final groups = ref.read(peopleGroupsProvider.notifier);
    try {
      await groups.remove(people);
      if (context.mounted) {
        await context.maybePop();
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to remove a group of people');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = PeopleMore.key(people);
    final all = ref.watch(Store.people.all()).valueOrNull ?? const [];
    final known = ref
        .watch(peopleGroupsProvider)
        .valueOrNull
        ?.where((group) => PeopleMore.key(group.people) == key)
        .firstOrNull;
    final group = known ?? (id: key, people: people, name: null);
    return FollowedTimeline(
      photos: groupPhotosProvider(key),
      origin: TimelineOrigin.category,
      title: group.title(all),
      empty: context.t.group_no_photos,
      error: context.t.scaffold_body_error_occurred,
      menuBuilder: (color, shadows) => PopupMenuButton<VoidCallback>(
        icon: Icon(Icons.more_vert_rounded, color: color, shadows: shadows),
        onSelected: (action) => action(),
        itemBuilder: (_) => [
          PopupMenuItem(value: () => unawaited(_rename(context, ref, group.name)), child: Text(context.t.rename_group)),
          PopupMenuItem(value: () => unawaited(_remove(context, ref)), child: Text(context.t.remove_group)),
        ],
      ),
    );
  }
}
