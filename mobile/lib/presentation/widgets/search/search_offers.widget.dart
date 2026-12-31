import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/smart/fold.dart';
import 'package:immich_mobile/drime/smart/search_offer.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/models/folder/recursive_folder.model.dart';
import 'package:immich_mobile/models/folder/root_folder.model.dart';
import 'package:immich_mobile/presentation/pages/category.page.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/providers/album_lists.provider.dart';
import 'package:immich_mobile/providers/folder.provider.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/trips.provider.dart';
import 'package:immich_mobile/providers/search/search_offers.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';

extension SearchOfferLook on SearchOffer {
  String title(BuildContext context) => switch (type) {
    .kind => kind?.title(context) ?? name,
    .area => context.t.search_nearby(place: name),
    _ => name,
  };

  String? about(BuildContext context) => switch (type) {
    .person => context.t.person,
    .album => context.t.album,
    // several may have the same name
    .folder => switch (id.lastIndexOf('/')) {
      < 0 => context.t.folder,
      final end => id.substring(0, end),
    },
    .kind => context.t.search_filter_media_type,
    _ => country,
  };

  IconData get icon => switch (type) {
    .person => Icons.person_outline_rounded,
    .city || .area => Icons.location_on_outlined,
    .country => Icons.public_rounded,
    .album => Icons.photo_album_outlined,
    .folder => Icons.folder_outlined,
    .kind => kind?.icon ?? Icons.category_outlined,
    .year => Icons.calendar_today_outlined,
  };

  Person get person => Person(id: id, name: name, updatedAt: updatedAt);
}

Widget _face(SearchOffer person, double radius) => CircleAvatar(
  radius: radius,
  backgroundImage: RemoteImageProvider(url: getFaceThumbnailUrl(person.id, updatedAt: person.updatedAt)),
);

/// Opens the page of an album, person, folder or kind.
Future<void> openOffer(BuildContext context, WidgetRef ref, SearchOffer offer) async {
  final router = context.router;
  switch (offer.type) {
    case .person:
      await router.push(PersonRoute(person: offer.person));
    case .album:
      final album = ref.read(remoteAlbumProvider).albums.where((album) => album.id == offer.id).firstOrNull;
      if (album != null) {
        await router.push(RemoteAlbumRoute(album: album));
      }
    case .kind:
      if (offer.kind case final kind?) {
        await router.push(CategoryRoute(kind: kind));
      }
    case .folder:
      final folders = ref.read(folderStructureProvider.notifier);
      await folders.fetchFolders(SortOrder.asc);
      final root = folders.current;
      RecursiveFolder? folder;
      for (final name in offer.id.split('/')) {
        final RootFolder? above = folder ?? root;
        folder = above?.subfolders.where((folder) => folder.name == name).firstOrNull;
      }
      if (folder != null) {
        await router.push(FolderRoute(folder: folder));
      }
    default:
      break;
  }
}

/// What fits while somebody types. A tap makes it a filter.
class SearchOfferRow extends StatelessWidget {
  final List<SearchOffer> offers;
  final ValueChanged<SearchOffer> onChosen;

  const SearchOfferRow({super.key, required this.offers, required this.onChosen});

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: offers.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (_, index) {
        final offer = offers[index];
        return ActionChip(
          key: ValueKey((offer.type, offer.id)),
          avatar: offer.type == .person ? _face(offer, 12) : Icon(offer.icon, size: 18),
          label: Text(offer.title(context)),
          onPressed: () => onChosen(offer),
        );
      },
    ),
  );
}

/// Albums, people, folders and kinds whose name fits. A tap opens them.
class SearchFoundList extends ConsumerWidget {
  final List<SearchOffer> found;
  final VoidCallback onOpened;

  const SearchFoundList({super.key, required this.found, required this.onOpened});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SliverList.builder(
    itemCount: found.length,
    itemBuilder: (_, index) {
      final offer = found[index];
      return ListTile(
        key: ValueKey((offer.type, offer.id)),
        leading: offer.type == .person ? _face(offer, 20) : CircleAvatar(child: Icon(offer.icon)),
        title: Text(offer.title(context)),
        subtitle: switch (offer.about(context)) {
          final about? => Text(about),
          null => null,
        },
        onTap: () {
          onOpened();
          unawaited(openOffer(context, ref, offer));
        },
      );
    },
  );
}

class _Heading extends StatelessWidget {
  final String text;
  final Widget? action;

  const _Heading(this.text, {this.action});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
    child: SizedBox(
      height: 40,
      child: Row(
        children: [
          Expanded(child: Text(text, style: context.textTheme.titleMedium)),
          ?action,
        ],
      ),
    ),
  );
}

/// The page before anything is typed: what was looked for before, people, places and kinds of the library, and ideas
class SearchStart extends ConsumerWidget {
  final ValueChanged<String> onSearch;
  final ValueChanged<List<SearchOffer>> onChosen;

  const SearchStart({super.key, required this.onSearch, required this.onChosen});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentSearchesProvider);
    final start = ref.watch(searchOffersProvider((query: '', words: ''))).valueOrNull ?? noOffers;
    final viewed = ref.watch(recentCoverProvider(PhotoKind.recentlyViewed)).valueOrNull;
    final shared = ref.watch(recentCoverProvider(PhotoKind.recentlyShared)).valueOrNull;
    final covers = ref.watch(searchCoversProvider([for (final search in recent) ?search.cover].join('\n'))).valueOrNull;
    List<SearchOffer> of(SearchOfferType type) => start.offers.where((offer) => offer.type == type).toList();
    final (people, cities, kinds) = (of(.person), of(.city), of(.kind));
    final ideas = _ideas(context, ref, people, start.winter);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (recent.isNotEmpty || viewed != null || shared != null) ...[
          _Heading(
            context.t.search_recent,
            action: recent.isEmpty
                ? null
                : TextButton(
                    onPressed: () => ref.read(recentSearchesProvider.notifier).clear(),
                    child: Text(context.t.clear),
                  ),
          ),
          SizedBox(
            height: 128,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final search in recent)
                  _RecentTile(
                    title: search.text,
                    cover: covers?[search.cover],
                    icon: Icons.search_rounded,
                    onTap: () => onSearch(search.text),
                  ),
                for (final (kind, cover) in [(PhotoKind.recentlyViewed, viewed), (PhotoKind.recentlyShared, shared)])
                  if (cover != null)
                    _RecentTile(
                      title: kind.title(context),
                      cover: cover,
                      icon: kind.icon,
                      onTap: () => context.pushRoute(CategoryRoute(kind: kind)),
                    ),
              ],
            ),
          ),
        ],
        if (ideas.isNotEmpty) ...[
          _Heading(context.t.search_ideas),
          _Chips([
            for (final (title, onTap) in ideas)
              ActionChip(
                avatar: const Icon(Icons.auto_awesome_outlined, size: 18),
                label: Text(title),
                onPressed: onTap,
              ),
          ]),
        ],
        if (people.isNotEmpty) ...[
          _Heading(context.t.people),
          SizedBox(
            height: 104,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final person in people)
                  GestureDetector(
                    key: ValueKey(person.id),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChosen([person]),
                    child: SizedBox(
                      width: 88,
                      child: Column(
                        children: [
                          _face(person, 36),
                          const SizedBox(height: 6),
                          Text(
                            person.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.textTheme.labelLarge,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        for (final (title, offers) in [(context.t.places, cities), (context.t.search_filter_media_type, kinds)])
          if (offers.isNotEmpty) ...[
            _Heading(title),
            SearchOfferRow(offers: offers, onChosen: (offer) => onChosen([offer])),
          ],
      ],
    );
  }

  /// The trips of the newest year, the town of the winters, and oneself with the first of the others
  List<(String, VoidCallback)> _ideas(
    BuildContext context,
    WidgetRef ref,
    List<SearchOffer> people,
    ({String city, List<String> photos})? winter,
  ) {
    final ideas = <(String, VoidCallback)>[];
    void open(String title, List<BaseAsset> photos) =>
        unawaited(context.pushRoute(TripRoute(title: title, assets: photos)));

    final trips = ref.watch(tripsProvider).valueOrNull ?? const [];
    if (trips.isNotEmpty) {
      int year(Trip trip) => trip.assets.first.createdAt.toLocal().year;
      final newest = year(trips.first);
      final title = context.t.search_trips_in(date: '$newest');
      ideas.add((
        title,
        () => open(title, [
          for (final trip in trips)
            if (year(trip) == newest) ...trip.assets,
        ]),
      ));
    }
    if (winter != null) {
      final title = context.t.search_city_winter(city: winter.city);
      final photos = ref.watch(searchCoversProvider(winter.photos.join('\n'))).valueOrNull;
      if (photos != null && photos.isNotEmpty) {
        ideas.add((title, () => open(title, [for (final name in winter.photos) ?photos[name]])));
      }
    }
    final name = foldText(ref.watch(currentUserProvider)?.name ?? '');
    final me = people.where((person) => name.isNotEmpty && foldText(person.name) == name).firstOrNull;
    if (people.where((person) => person.id != me?.id).firstOrNull case final other?) {
      ideas.add((me == null ? other.name : context.t.search_me_and(name: other.name), () => onChosen([?me, other])));
    }
    return ideas;
  }
}

class _Chips extends StatelessWidget {
  final List<Widget> chips;

  const _Chips(this.chips);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Wrap(spacing: 8, children: chips),
  );
}

class _RecentTile extends StatelessWidget {
  final String title;
  final BaseAsset? cover;
  final IconData icon;
  final VoidCallback onTap;

  const _RecentTile({required this.title, required this.cover, required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.only(right: 10),
      child: SizedBox(
        width: 96,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: const BorderRadius.all(Radius.circular(16)),
              child: SizedBox.square(
                dimension: 96,
                child: switch (cover) {
                  final cover? => Thumbnail.fromAsset(asset: cover, size: const Size.square(288)),
                  null => ColoredBox(color: context.colorScheme.surfaceContainerHighest, child: Icon(icon)),
                },
              ),
            ),
            const SizedBox(height: 6),
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.textTheme.labelLarge),
          ],
        ),
      ),
    ),
  );
}
