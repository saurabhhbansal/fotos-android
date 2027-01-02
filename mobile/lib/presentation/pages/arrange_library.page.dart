import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/library_arrangement.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/pages/category.page.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/providers/library_arrangement.provider.dart';
import 'package:immich_mobile/routing/router.dart';

extension on LibrarySection {
  String title(BuildContext context) => switch (this) {
    .pinned => context.t.pinned,
    .cards => context.t.cards,
    .recentDays => context.t.recent_days,
    .mediaTypes => context.t.media_types,
    .utilities => context.t.utilities,
    .devices => context.t.devices,
    .folders => context.t.folders,
  };
}

extension on LibraryCard {
  String title(BuildContext context) => switch (this) {
    .people => context.t.people,
    .places => context.t.places,
    .onThisDevice => context.t.on_this_device,
    .memories => context.t.memories,
    .featured => context.t.featured_photos,
    .trips => context.t.trips,
  };

  IconData get icon => switch (this) {
    .people => Icons.people_outline_rounded,
    .places => Icons.map_outlined,
    .onThisDevice => Icons.smartphone_rounded,
    .memories => Icons.history_rounded,
    .featured => Icons.auto_awesome_outlined,
    .trips => Icons.flight_rounded,
  };

  PageRouteInfo get route => switch (this) {
    .people => const PeopleCollectionRoute(),
    .places => const PlaceRoute(),
    .onThisDevice => const LocalAlbumsRoute(),
    .memories => const MemoryListRoute(),
    .featured => const FeaturedRoute(),
    .trips => const TripsRoute(),
  };
}

/// Something that is pinned to the Library page, or can be: a kind of photos, a card or an album
class LibraryPin {
  final String key;
  final String title;
  final IconData icon;
  final PageRouteInfo route;
  final PhotoKind? kind;
  final LibraryCard? card;
  final RemoteAlbum? album;

  LibraryPin.ofKind(BuildContext context, PhotoKind this.kind)
    : key = kind.name,
      title = kind.title(context),
      icon = kind.icon,
      route = CategoryRoute(kind: kind),
      card = null,
      album = null;

  LibraryPin.ofCard(BuildContext context, LibraryCard this.card)
    : key = 's.${card.name}',
      title = card.title(context),
      icon = card.icon,
      route = card.route,
      kind = null,
      album = null;

  LibraryPin.ofAlbum(RemoteAlbum this.album)
    : key = 'a.${album.id}',
      title = album.name,
      icon = Icons.photo_album_outlined,
      route = RemoteAlbumRoute(album: album),
      kind = null,
      card = null;
}

/// Everything that can be pinned now, by its key
Map<String, LibraryPin> _pinnable(BuildContext context, WidgetRef ref) {
  final kinds = ref.watch(photoKindsProvider).valueOrNull ?? const <PhotoKind, int>{};
  final albums = ref.watch(remoteAlbumProvider).albums;
  final pins = [
    for (final card in LibraryCard.values) LibraryPin.ofCard(context, card),
    for (final album in albums) LibraryPin.ofAlbum(album),
    for (final kind in kinds.keys) LibraryPin.ofKind(context, kind),
  ];
  return {for (final pin in pins) pin.key: pin};
}

/// What is pinned, in its order. An album that was deleted, and a kind without photos, are not there.
List<LibraryPin> pinsOf(BuildContext context, WidgetRef ref) {
  final all = _pinnable(context, ref);
  return [for (final key in ref.watch(libraryArrangementProvider.select((library) => library.pinned))) ?all[key]];
}

/// The picture of an album
final albumCoverProvider = FutureProvider.autoDispose.family<BaseAsset?, String>(
  (ref, id) => ref.watch(assetServiceProvider).getRemoteAsset(id),
);

/// Pins and the order of the Library page (`PinnedEditor`, "Reorder" and the lists of kinds on the iPhone)
@RoutePage()
class ArrangeLibraryPage extends ConsumerWidget {
  const ArrangeLibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryArrangementProvider);
    final change = ref.read(libraryArrangementProvider.notifier);
    final kinds = ref.watch(photoKindsProvider).valueOrNull ?? const <PhotoKind, int>{};
    final pinnable = _pinnable(context, ref);
    final pins = pinsOf(context, ref);

    Widget order<T extends Enum>(
      String title,
      LibraryList list,
      List<T> known,
      String Function(T) name, {
      bool Function(T)? isThere,
    }) {
      final shown = library.inOrder(list, known).where(isThere ?? (_) => true).toList();
      return _OrderList(
        title: title,
        items: [for (final value in shown) (key: value.name, title: name(value))],
        onMoved: (order) =>
            change.move(list, known, [for (final key in order) shown.firstWhere((value) => value.name == key)]),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(context.t.arrange_library),
        actions: [TextButton(onPressed: change.reset, child: Text(context.t.reset))],
      ),
      body: CustomScrollView(
        slivers: [
          _OrderList(
            title: context.t.pinned,
            items: [for (final pin in pins) (key: pin.key, title: pin.title)],
            onMoved: change.movePinned,
            onRemoved: change.unpin,
          ),
          SliverToBoxAdapter(
            child: ExpansionTile(
              leading: const Icon(Icons.add_circle_outline_rounded),
              title: Text(context.t.suggestions),
              shape: const Border(),
              children: [
                for (final pin in pinnable.values)
                  if (!library.pinned.contains(pin.key))
                    ListTile(
                      leading: Icon(pin.icon),
                      title: Text(pin.title),
                      trailing: const Icon(Icons.push_pin_outlined),
                      onTap: () => change.pin(pin.key),
                    ),
              ],
            ),
          ),
          order(context.t.sections, .sections, LibrarySection.values, (section) => section.title(context)),
          order(context.t.cards, .cards, LibraryCard.values, (card) => card.title(context)),
          for (final isUtility in [false, true])
            order(
              isUtility ? context.t.utilities : context.t.media_types,
              isUtility ? .utilities : .mediaTypes,
              PhotoKind.values.where((kind) => kind.isUtility == isUtility).toList(),
              (kind) => kind.title(context),
              isThere: kinds.containsKey,
            ),
          SliverToBoxAdapter(child: SizedBox(height: 32 + context.padding.bottom)),
        ],
      ),
    );
  }
}

class _OrderList extends StatelessWidget {
  final String title;
  final List<({String key, String title})> items;
  final ValueChanged<List<String>> onMoved;
  final ValueChanged<String>? onRemoved;

  const _OrderList({required this.title, required this.items, required this.onMoved, this.onRemoved});

  @override
  Widget build(BuildContext context) => SliverMainAxisGroup(
    slivers: [
      if (items.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
            child: Text(title, style: context.textTheme.titleSmall?.copyWith(color: context.primaryColor)),
          ),
        ),
      SliverReorderableList(
        itemCount: items.length,
        onReorderItem: (from, to) {
          final keys = [for (final item in items) item.key];
          keys.insert(to, keys.removeAt(from));
          onMoved(keys);
        },
        itemBuilder: (context, index) {
          final item = items[index];
          return Material(
            key: ValueKey(item.key),
            color: context.colorScheme.surface,
            child: ListTile(
              title: Text(item.title),
              leading: onRemoved == null
                  ? null
                  : IconButton(
                      tooltip: context.t.unpin,
                      icon: Icon(Icons.remove_circle_outline_rounded, color: context.colorScheme.error),
                      onPressed: () => onRemoved!(item.key),
                    ),
              trailing: ReorderableDragStartListener(index: index, child: const Icon(Icons.drag_handle_rounded)),
            ),
          );
        },
      ),
    ],
  );
}
