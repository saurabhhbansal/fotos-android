import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';

/// Whether [count] people should become one
Future<bool> askToMerge(BuildContext context, int count) async =>
    await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (context) => AlertDialog(
        title: Text(context.t.merge_people_count(count: count)),
        content: Text(context.t.merge_people_count_hint),
        actions: [
          TextButton(onPressed: () => context.pop(false), child: Text(context.t.cancel)),
          TextButton(onPressed: () => context.pop(true), child: Text(context.t.merge)),
        ],
      ),
    ) ??
    false;

/// Everybody but [without], the most alike first, to choose some. Tells the choice once it was confirmed.
class PersonPickModal extends ConsumerStatefulWidget {
  final Person without;

  const PersonPickModal({super.key, required this.without});

  @override
  ConsumerState<PersonPickModal> createState() => _PersonPickModalState();
}

class _PersonPickModalState extends ConsumerState<PersonPickModal> {
  final _chosen = <String>{};

  /// Null until it is known: a list that sorts itself anew under the finger would merge the wrong ones.
  Map<String, int>? _places;

  @override
  void initState() {
    super.initState();
    unawaited(_compare());
  }

  Future<void> _compare() async {
    var alike = const <String>[];
    try {
      alike = await DrimeService.instance.alikePeople(widget.without.id);
    } on Exception {
      // then as in the list of people
    }
    if (mounted) {
      setState(() => _places = {for (final (index, id) in alike.indexed) id: index});
    }
  }

  Future<void> _merge(List<Person> people) async {
    final chosen = people.where((person) => _chosen.contains(person.id)).toList();
    if (await askToMerge(context, chosen.length + 1) && mounted) {
      context.pop(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final places = _places;
    final people = [
      for (final person in ref.watch(Store.people.all()).valueOrNull ?? const <Person>[])
        if (person.id != widget.without.id) person,
    ];
    if (places != null) {
      mergeSort(people, compare: (a, b) => (places[a.id] ?? places.length) - (places[b.id] ?? places.length));
    }

    return AlertDialog(
      title: Text(context.t.merge_person),
      contentPadding: const EdgeInsets.symmetric(vertical: 16),
      content: SizedBox(
        width: double.maxFinite,
        child: places == null
            ? const Center(heightFactor: 2, child: CircularProgressIndicator())
            : ListView.builder(
                shrinkWrap: true,
                itemCount: people.length,
                itemBuilder: (_, index) {
                  final person = people[index];
                  return CheckboxListTile(
                    key: ValueKey(person.id),
                    value: _chosen.contains(person.id),
                    secondary: CircleAvatar(
                      backgroundImage: RemoteImageProvider(
                        url: getFaceThumbnailUrl(person.id, updatedAt: person.updatedAt),
                      ),
                    ),
                    title: Text(person.name.nullIfEmpty ?? context.t.no_name),
                    onChanged: (isOn) =>
                        setState(() => isOn ?? false ? _chosen.add(person.id) : _chosen.remove(person.id)),
                  );
                },
              ),
      ),
      actions: [
        TextButton(onPressed: () => context.pop(), child: Text(context.t.cancel)),
        TextButton(onPressed: _chosen.isEmpty ? null : () => _merge(people), child: Text(context.t.merge)),
      ],
    );
  }
}
