import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/presentation/actions/not_this_person.action.dart';
import 'package:immich_mobile/presentation/actions/quiet_person.action.dart';
import 'package:immich_mobile/presentation/widgets/bottom_sheet/general_bottom_sheet.widget.dart';
import 'package:immich_mobile/presentation/widgets/people/person_option_sheet.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/utils/people.utils.dart';
import 'package:immich_mobile/widgets/common/person_sliver_app_bar.dart';

@RoutePage()
class PersonPage extends ConsumerStatefulWidget {
  final Person person;

  const PersonPage({super.key, required this.person});

  @override
  ConsumerState<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends ConsumerState<PersonPage> {
  late Person _person;

  @override
  void initState() {
    super.initState();
    _person = widget.person;
  }

  Future<void> handleEditName(BuildContext context) async {
    final newName = await showNameEditModal(context, _person);

    if (newName != null && newName.isNotEmpty) {
      setState(() {
        _person = _person.copyWith(name: newName);
      });
    }
  }

  Future<void> handleEditBirthday(BuildContext context) async {
    final birthday = await showBirthdayEditModal(context, _person);

    if (birthday != null) {
      setState(() {
        _person = _person.copyWith(birthDate: birthday);
      });
    }
  }

  /// The person of this page stays, with the name one of the two has.
  Future<void> handleMerge(BuildContext context) async {
    final other = await showPersonPickModal(context, without: _person);
    if (other == null) {
      return;
    }
    try {
      await ref.read(Store.people).merge(_person.id, [other.id]);
      if (mounted && _person.name.isEmpty) {
        setState(() => _person = _person.copyWith(name: other.name));
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to merge people');
    }
  }

  Future<void> handleHide(BuildContext context) async {
    try {
      await ref.read(Store.people).updateHidden(_person.id, true);
      if (context.mounted) {
        await context.maybePop();
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to hide a person');
    }
  }

  Future<void> showOptionSheet(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: context.colorScheme.surface,
      isScrollControlled: true,
      builder: (sheet) => Consumer(
        builder: (_, ref, _) => PersonOptionSheet(
          onEditName: () async {
            await handleEditName(sheet);
            ContextHelper(sheet).pop();
          },
          onEditBirthday: () async {
            await handleEditBirthday(sheet);
            ContextHelper(sheet).pop();
          },
          onMerge: () async {
            await handleMerge(sheet);
            ContextHelper(sheet).pop();
          },
          onHide: () async {
            ContextHelper(sheet).pop();
            await handleHide(context);
          },
          isQuiet: ref.watch(quietPeopleProvider).valueOrNull?.contains(_person.id) ?? false,
          onQuiet: () async {
            final isQuiet = ref.read(quietPeopleProvider).valueOrNull?.contains(_person.id) ?? false;
            ContextHelper(sheet).pop();
            await setPersonQuiet(context, _person.id, isQuiet: !isQuiet);
          },
          birthdayExists: _person.birthDate != null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        timelineServiceProvider.overrideWith((ref) {
          final user = ref.watch(currentUserProvider);
          if (user == null) {
            throw Exception('User must be logged in to view person timeline');
          }

          final timelineService = ref.watch(timelineFactoryProvider).person(user.id, _person.id);
          ref.onDispose(timelineService.dispose);
          return timelineService;
        }),
      ],
      child: Timeline(
        bottomSheet: GeneralBottomSheet(
          minChildSize: 0.23,
          more: [
            .new(
              action: NotThisPersonAction(source: .timeline, personId: _person.id),
            ),
          ],
        ),
        appBar: PersonSliverAppBar(
          person: _person,
          onNameTap: () => handleEditName(context),
          onBirthdayTap: () => handleEditBirthday(context),
          onShowOptions: () => showOptionSheet(context),
        ),
      ),
    );
  }
}
