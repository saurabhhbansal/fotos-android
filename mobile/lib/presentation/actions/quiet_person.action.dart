import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/featured.provider.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

/// People on the photo who still come up in what the app picks by itself
final _stateProvider = Provider.family.autoDispose<List<Person>, ActionSource>((ref, source) {
  final photo = ref.watch(assetsActionProvider(source)).assets.singleOrNull;
  if (photo == null) {
    return const [];
  }
  final people = ref.watch(Store.people.forAsset(photoName(photo))).valueOrNull ?? const <Person>[];
  if (people.isEmpty) {
    return const [];
  }
  final quiet = ref.watch(quietPeopleProvider).valueOrNull;
  return quiet == null ? const [] : people.where((person) => !quiet.contains(person.id)).toList();
}, dependencies: [assetsActionProvider]);

/// Memories, Featured Photos and the widgets leave this person out, or take them in again. Nothing is hidden.
Future<void> setPersonQuiet(BuildContext context, String personId, {required bool isQuiet}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final message = isQuiet ? context.t.person_not_featured : context.t.person_featured_again;
  try {
    await DrimeService.instance.setQuiet(personId, isQuiet);
    container
      ..invalidate(quietPeopleProvider)
      ..invalidate(memoriesProvider)
      ..invalidate(featuredProvider);
    container.read(toastServiceProvider).success(message);
  } catch (error, stack) {
    handleError(error, stack: stack, description: 'Failed to change whether a person is featured');
  }
}

class QuietPersonAction extends AssetActionBuilder {
  const QuietPersonAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final people = ref.watch(_stateProvider(source));
    if (people.isEmpty) {
      return null;
    }
    return .new(
      icon: Icons.person_off_outlined,
      label: context.t.dont_feature_person,
      onAction: () => _choose(context, people),
    );
  }

  Future<void> _choose(BuildContext context, List<Person> people) async {
    var chosen = people.length == 1 ? people.single.id : null;
    chosen ??= await showDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(context.t.dont_feature_person),
        children: [
          for (final person in people)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialog).pop(person.id),
              child: Text(person.name.isEmpty ? context.t.unknown : person.name),
            ),
        ],
      ),
    );
    if (chosen != null && context.mounted) {
      await setPersonQuiet(context, chosen, isQuiet: true);
    }
  }
}
