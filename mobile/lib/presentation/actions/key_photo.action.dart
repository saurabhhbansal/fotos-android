import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

/// The one photo, and who is on it
final _stateProvider = Provider.family.autoDispose<({String photo, List<Person> people})?, ActionSource>((ref, source) {
  final asset = ref.watch(assetsActionProvider(source)).assets.singleOrNull;
  if (asset == null) {
    return null;
  }
  final photo = photoName(asset);
  return (photo: photo, people: ref.watch(Store.people.forAsset(photo)).valueOrNull ?? const []);
}, dependencies: [assetsActionProvider]);

/// Makes a photo the picture of a person on it. Without [personId] it is asked who, if there are several.
class KeyPhotoAction extends AssetActionBuilder {
  final String? personId;

  const KeyPhotoAction({required super.source, this.personId});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final state = ref.watch(_stateProvider(source));
    final people = state?.people.where((person) => personId == null || person.id == personId).toList();
    if (state == null || people == null || people.isEmpty) {
      return null;
    }
    return .new(
      icon: Icons.account_circle_outlined,
      label: context.t.make_key_photo,
      onAction: () => _choose(context, ref, state.photo, people),
    );
  }

  Future<void> _choose(BuildContext context, WidgetRef ref, String photo, List<Person> people) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final clearSelection = ref.read(clearSelectionProvider(source));
    final message = context.t.key_photo_set;
    final person = people.length == 1
        ? people.single.id
        : await showDialog<String>(
            context: context,
            builder: (dialog) => SimpleDialog(
              title: Text(context.t.make_key_photo),
              children: [
                for (final person in people)
                  SimpleDialogOption(
                    onPressed: () => Navigator.of(dialog).pop(person.id),
                    child: Text(person.name.nullIfEmpty ?? context.t.no_name),
                  ),
              ],
            ),
          );
    if (person == null) {
      return;
    }
    try {
      await container.read(Store.people).updateCover(person, photo);
      container.read(toastServiceProvider).success(message);
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to choose the picture of a person');
    }
  }
}
