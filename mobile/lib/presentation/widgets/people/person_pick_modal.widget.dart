import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';

/// Everybody but [without], to choose one. Tells the choice once it was confirmed.
class PersonPickModal extends ConsumerWidget {
  final Person without;

  const PersonPickModal({super.key, required this.without});

  Future<void> _choose(BuildContext context, Person person) async {
    final isSure = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (context) => AlertDialog(
        title: Text(context.t.merge_people),
        content: Text(context.t.merge_people_prompt),
        actions: [
          TextButton(onPressed: () => context.pop(false), child: Text(context.t.cancel)),
          TextButton(onPressed: () => context.pop(true), child: Text(context.t.merge)),
        ],
      ),
    );
    if ((isSure ?? false) && context.mounted) {
      context.pop(person);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final people = (ref.watch(Store.people.all()).valueOrNull ?? const []).where((person) => person.id != without.id);

    return AlertDialog(
      title: Text(context.t.merge_person),
      contentPadding: const EdgeInsets.symmetric(vertical: 16),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final person in people)
              ListTile(
                key: ValueKey(person.id),
                leading: CircleAvatar(
                  backgroundImage: RemoteImageProvider(
                    url: getFaceThumbnailUrl(person.id, updatedAt: person.updatedAt),
                  ),
                ),
                title: Text(person.name.nullIfEmpty ?? context.t.no_name),
                onTap: () => _choose(context, person),
              ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => context.pop(), child: Text(context.t.cancel))],
    );
  }
}
