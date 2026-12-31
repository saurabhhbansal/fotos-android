import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';

/// People who are often in photos together, and groups somebody made
class PeopleGroups extends AutoDisposeAsyncNotifier<List<PeopleGroup>> {
  @override
  Future<List<PeopleGroup>> build() {
    // somebody got a name, was merged or hidden
    ref.watch(Store.people.all());
    return DrimeService.instance.peopleGroups();
  }

  Future<void> make(List<String> people, {String? name}) async =>
      state = AsyncData(await DrimeService.instance.peopleGroups(people: people, name: name));

  /// It is not suggested again.
  Future<void> remove(List<String> people) async =>
      state = AsyncData(await DrimeService.instance.peopleGroups(people: people, isRemoved: true));
}

final peopleGroupsProvider = AutoDisposeAsyncNotifierProvider<PeopleGroups, List<PeopleGroup>>(PeopleGroups.new);

/// The photos with all of the people of a group ([PeopleMore.key]), newest first
final groupPhotosProvider = FutureProvider.autoDispose.family<List<BaseAsset>, String>((ref, key) async {
  final db = ref.watch(driftProvider);
  final names = await DrimeService.instance.fitting([
    {'personIds': key.split('+')},
  ]);
  final photos = await photosByName(db, names);
  return [for (final name in names) ?photos[name]];
});

extension PeopleGroupName on PeopleGroup {
  /// Their names, if the group has none
  String title(List<Person> all) {
    if (name case final name? when name.isNotEmpty) {
      return name;
    }
    final names = {for (final person in all) person.id: person.name};
    return [
      for (final person in people)
        if (names[person] case final name? when name.isNotEmpty) name,
    ].join(', ');
  }
}
