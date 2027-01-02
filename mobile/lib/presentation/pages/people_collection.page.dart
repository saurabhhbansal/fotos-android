import 'dart:async';
import 'dart:math';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/data/store/person.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/presentation/widgets/people/person_pick_modal.widget.dart';
import 'package:immich_mobile/providers/infrastructure/people_groups.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';
import 'package:immich_mobile/utils/people.utils.dart';
import 'package:immich_mobile/widgets/common/people_consent.dart';
import 'package:immich_mobile/widgets/common/search_field.dart';

@RoutePage()
class PeopleCollectionPage extends ConsumerStatefulWidget {
  const PeopleCollectionPage({super.key});

  @override
  ConsumerState<PeopleCollectionPage> createState() => _PeopleCollectionPageState();
}

class _PeopleCollectionPageState extends ConsumerState<PeopleCollectionPage> {
  final FocusNode _formFocus = FocusNode();
  String? _search;
  bool _showsHidden = false;

  /// Those chosen to do something with, in this order; null while nobody is being chosen
  List<Person>? _chosen;

  @override
  void dispose() {
    _formFocus.dispose();
    super.dispose();
  }

  void _choose(Person person) => setState(() {
    final chosen = _chosen ??= [];
    final before = chosen.length;
    chosen.removeWhere((other) => other.id == person.id);
    if (chosen.length == before) {
      chosen.add(person);
    }
  });

  Future<void> _do(String what, Future<void> Function(PersonMutations people, List<Person> chosen) work) async {
    final chosen = _chosen ?? const [];
    setState(() => _chosen = null);
    try {
      await work(ref.read(Store.people), chosen);
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to $what people');
    }
  }

  Future<void> _merge() async {
    final chosen = _chosen ?? const [];
    if (await askToMerge(context, chosen.length) && mounted) {
      await _do('merge', (people, chosen) {
        // the one with a name stays
        final stays = chosen.firstWhere((person) => person.name.isNotEmpty, orElse: () => chosen.first);
        return people.merge(stays.id, [
          for (final person in chosen)
            if (person.id != stays.id) person.id,
        ]);
      });
    }
  }

  Widget _editBar(BuildContext context, List<Person> chosen, {required bool areHidden}) {
    final areFavorites = chosen.isNotEmpty && chosen.every((person) => person.isFavorite);
    final canJoin = chosen.length > 1;
    return BottomAppBar(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          IconButton(
            tooltip: areFavorites ? context.t.unfavorite : context.t.favorite,
            onPressed: chosen.isEmpty
                ? null
                : () => _do('favorite', (people, chosen) async {
                    for (final person in chosen) {
                      await people.updateFavorite(person.id, !areFavorites);
                    }
                  }),
            icon: Icon(areFavorites ? Icons.favorite_rounded : Icons.favorite_border_rounded),
          ),
          IconButton(
            tooltip: context.t.merge_people,
            onPressed: canJoin ? _merge : null,
            icon: const Icon(Icons.merge_rounded),
          ),
          if (!areHidden)
            IconButton(
              tooltip: context.t.people_group_create,
              onPressed: canJoin
                  ? () => _do(
                      'group',
                      (_, chosen) =>
                          ref.read(peopleGroupsProvider.notifier).make([for (final person in chosen) person.id]),
                    )
                  : null,
              icon: const Icon(Icons.group_add_outlined),
            ),
          IconButton(
            tooltip: areHidden ? context.t.unhide_person : context.t.hide_person,
            onPressed: chosen.isEmpty
                ? null
                : () => _do('hide', (people, chosen) async {
                    for (final person in chosen) {
                      await people.updateHidden(person.id, !areHidden);
                    }
                  }),
            icon: Icon(areHidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hidden = ref.watch(Store.people.hidden()).valueOrNull ?? const [];
    // the last one was shown again
    final showsHidden = _showsHidden && hidden.isNotEmpty;
    final people = ref.watch(showsHidden ? Store.people.hidden() : Store.people.all());

    final chosen = _chosen;
    final groups = showsHidden ? const <PeopleGroup>[] : ref.watch(peopleGroupsProvider).valueOrNull ?? const [];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isTablet = constraints.maxWidth > 600;
        final isPortrait = context.orientation == Orientation.portrait;

        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: _search == null && chosen == null,
            leading: chosen == null
                ? null
                : IconButton(
                    tooltip: context.t.cancel,
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => _chosen = null),
                  ),
            title: chosen != null
                ? Text(chosen.isEmpty ? context.t.people_select : context.t.people_selected(count: chosen.length))
                : _search != null
                ? SearchField(
                    focusNode: _formFocus,
                    onTapOutside: (_) => _formFocus.unfocus(),
                    onChanged: (value) => setState(() => _search = value),
                    filled: true,
                    hintText: context.t.filter_people,
                    autofocus: true,
                  )
                : Text(showsHidden ? context.t.people_hidden : context.t.people),
            actions: [
              if (chosen == null && (people.valueOrNull?.isNotEmpty ?? false))
                IconButton(
                  icon: const Icon(Icons.checklist_rounded),
                  tooltip: context.t.people_select,
                  onPressed: () => setState(() => _chosen = []),
                ),
              if (chosen == null && hidden.isNotEmpty)
                IconButton(
                  icon: Icon(showsHidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  tooltip: showsHidden ? context.t.people : context.t.people_hidden,
                  onPressed: () => setState(() => _showsHidden = !showsHidden),
                ),
              IconButton(
                tooltip: _search != null ? context.t.close : context.t.search,
                icon: Icon(_search != null ? Icons.close : Icons.search),
                onPressed: () {
                  setState(() => _search = _search == null ? '' : null);
                },
              ),
            ],
          ),
          bottomNavigationBar: chosen == null ? null : _editBar(context, chosen, areHidden: showsHidden),
          body: SafeArea(
            child: people.when(
              data: (people) {
                final List<Person> filtered;
                if (_search != null) {
                  filtered = people.where((person) {
                    return person.name.toLowerCase().removeDiacritics().contains(
                      _search!.toLowerCase().removeDiacritics(),
                    );
                  }).toList();
                } else {
                  filtered = people;
                }
                if (people.isEmpty && !showsHidden && _search == null) {
                  return const PeopleOffer();
                }
                final everybody = people;
                return CustomScrollView(
                  slivers: [
                    if (groups.isNotEmpty && _search == null && chosen == null)
                      SliverToBoxAdapter(
                        child: _Groups(groups: groups, people: everybody),
                      ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      sliver: SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: isTablet ? 6 : 3,
                          childAspectRatio: 0.85,
                          mainAxisSpacing: isPortrait && isTablet ? 36 : 0,
                        ),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final person = filtered[index];

                          return Column(
                            key: ValueKey(person.id),
                            children: [
                              GestureDetector(
                                onTap: () => chosen != null
                                    ? _choose(person)
                                    : unawaited(context.pushRoute(PersonRoute(person: person))),
                                onLongPress: () => _choose(person),
                                child: _Marked(
                                  isChosen: chosen?.any((other) => other.id == person.id) ?? false,
                                  isFavorite: person.isFavorite,
                                  child: Material(
                                    shape: const CircleBorder(side: BorderSide.none),
                                    elevation: 3,
                                    child: CircleAvatar(
                                      key: ValueKey(person.id),
                                      maxRadius: isTablet ? 100 / 2 : 96 / 2,
                                      backgroundImage: RemoteImageProvider(
                                        url: getFaceThumbnailUrl(person.id, updatedAt: person.updatedAt),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              GestureDetector(
                                onTap: () => chosen != null
                                    ? _choose(person)
                                    : showsHidden
                                    ? ref.read(Store.people).updateHidden(person.id, false)
                                    : showNameEditModal(context, person),
                                child: showsHidden && chosen == null
                                    ? Text(
                                        context.t.unhide_person,
                                        style: context.textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w500,
                                          color: context.colorScheme.primary,
                                        ),
                                      )
                                    : person.name.isEmpty
                                    ? Text(
                                        context.t.add_a_name,
                                        style: context.textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w500,
                                          color: context.colorScheme.primary,
                                        ),
                                      )
                                    : Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 16.0),
                                        child: Text(
                                          person.name,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500),
                                        ),
                                      ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
              error: (error, stack) => const Text("error"),
              loading: () => const Center(child: CircularProgressIndicator()),
            ),
          ),
        );
      },
    );
  }
}

/// Says on a picture whether somebody was chosen, or is a favorite
class _Marked extends StatelessWidget {
  final bool isChosen;
  final bool isFavorite;
  final Widget child;

  const _Marked({required this.isChosen, required this.isFavorite, required this.child});

  @override
  Widget build(BuildContext context) => Semantics(
    selected: isChosen,
    child: Stack(
      children: [
        child,
        if (isChosen)
          Positioned(
            right: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
              child: Icon(Icons.check_circle_rounded, color: context.primaryColor),
            ),
          ),
        if (isFavorite)
          const Positioned(
            right: 2,
            top: 2,
            child: Icon(
              Icons.favorite_rounded,
              size: 20,
              color: Colors.white,
              shadows: [Shadow(blurRadius: 4, color: Colors.black)],
            ),
          ),
      ],
    ),
  );
}

/// People who are often in photos together
class _Groups extends StatelessWidget {
  final List<PeopleGroup> groups;
  final List<Person> people;

  const _Groups({required this.groups, required this.people});

  @override
  Widget build(BuildContext context) {
    final known = {for (final person in people) person.id: person};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(context.t.people_groups, style: context.textTheme.titleMedium),
        ),
        SizedBox(
          height: 112,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: groups.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (_, index) {
              final group = groups[index];
              return GestureDetector(
                key: ValueKey(group.id),
                behavior: HitTestBehavior.opaque,
                onTap: () => context.pushRoute(PeopleGroupRoute(people: group.people)),
                child: SizedBox(
                  width: 140,
                  child: Column(
                    children: [
                      SizedBox(
                        height: 64,
                        width: 124,
                        child: Stack(
                          children: [
                            for (final (index, id) in group.people.take(3).indexed)
                              Positioned(
                                left: index * 60 / max(1, min(3, group.people.length) - 1),
                                child: CircleAvatar(
                                  radius: 32,
                                  backgroundImage: RemoteImageProvider(
                                    url: getFaceThumbnailUrl(id, updatedAt: known[id]?.updatedAt),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        group.title(people),
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: context.textTheme.labelLarge,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
