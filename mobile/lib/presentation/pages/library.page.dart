import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/library_arrangement.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/extensions/asyncvalue_extensions.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/pages/arrange_library.page.dart';
import 'package:immich_mobile/presentation/pages/category.page.dart';
import 'package:immich_mobile/presentation/pages/day.page.dart';
import 'package:immich_mobile/presentation/widgets/images/cover_tile.widget.dart';
import 'package:immich_mobile/presentation/widgets/images/local_album_thumbnail.widget.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/presentation/widgets/map/places_thumbnail.widget.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/providers/infrastructure/device.provider.dart';
import 'package:immich_mobile/providers/infrastructure/featured.provider.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/trips.provider.dart';
import 'package:immich_mobile/providers/library_arrangement.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';
import 'package:immich_mobile/widgets/common/immich_sliver_app_bar.dart';

@RoutePage()
class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final order = ref.watch(libraryArrangementProvider).inOrder(LibraryList.sections, LibrarySection.values);
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          const ImmichSliverAppBar(snap: false, floating: false, pinned: true, showUploadButton: false),
          const _ActionButtonGrid(),
          for (final section in order)
            switch (section) {
              .pinned => const _PinnedRow(),
              .cards => const _CollectionCards(),
              .recentDays => const _RecentDays(),
              .mediaTypes => const _KindList(isUtility: false),
              .utilities => const _KindList(isUtility: true),
              .devices => const _DeviceList(),
              .folders => const _QuickAccessButtonList(),
            },
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => context.pushRoute(const ArrangeLibraryRoute()),
                  icon: const Icon(Icons.swap_vert_rounded),
                  label: Text(context.t.arrange_library),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionButtonGrid extends ConsumerWidget {
  const _ActionButtonGrid();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isTrashEnable = ref.watch(serverInfoProvider.select((state) => state.serverFeatures.trash));

    return SliverPadding(
      padding: const EdgeInsets.only(left: 16, top: 16, right: 16, bottom: 12),
      sliver: SliverToBoxAdapter(
        child: Column(
          children: [
            Row(
              children: [
                _ActionButton(
                  icon: Icons.favorite_outline_rounded,
                  onTap: () => context.pushRoute(const FavoriteRoute()),
                  label: context.t.favorites,
                ),
                const SizedBox(width: 8),
                _ActionButton(
                  icon: Icons.lock_outline_rounded,
                  onTap: () => context.pushRoute(const LockedFolderRoute()),
                  label: context.t.locked_folder,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _ActionButton(
                  icon: Icons.filter_none_rounded,
                  onTap: () => context.pushRoute(const DuplicatesRoute()),
                  label: context.t.duplicates,
                ),
                isTrashEnable ? const SizedBox(width: 8) : const SizedBox.shrink(),
                isTrashEnable
                    ? _ActionButton(
                        icon: Icons.delete_outline_rounded,
                        onTap: () => context.pushRoute(const TrashRoute()),
                        label: context.t.trash,
                      )
                    : const SizedBox.shrink(),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.icon, required this.onTap, required this.label});

  final IconData icon;
  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: FilledButton.icon(
        onPressed: onTap,
        label: Padding(
          padding: const EdgeInsets.only(left: 4.0),
          child: Text(label, style: TextStyle(color: context.colorScheme.onSurface, fontSize: 15)),
        ),
        style: FilledButton.styleFrom(
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          backgroundColor: context.colorScheme.surfaceContainerLow,
          alignment: Alignment.centerLeft,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.all(Radius.circular(25)),
            side: BorderSide(color: context.colorScheme.onSurface.withAlpha(10), width: 1),
          ),
        ),
        icon: Icon(icon, color: context.primaryColor),
      ),
    );
  }
}

class _CollectionCards extends ConsumerWidget {
  const _CollectionCards();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cards = ref.watch(libraryArrangementProvider).inOrder(LibraryList.cards, LibraryCard.values);
    // (until it is known, and when it can't be found out, the card is there)
    bool has(AsyncValue<List<Object>> photos) => photos.valueOrNull?.isNotEmpty ?? true;
    final isEmpty = {
      if (!has(ref.watch(memoriesProvider))) LibraryCard.memories,
      if (!has(ref.watch(featuredProvider))) LibraryCard.featured,
      if (!has(ref.watch(tripsProvider))) LibraryCard.trips,
    };
    return SliverPadding(
      padding: const EdgeInsets.only(left: 16, top: 12, right: 16),
      sliver: SliverToBoxAdapter(
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final card in cards)
              if (!isEmpty.contains(card))
                switch (card) {
                  .people => const _PeopleCollectionCard(),
                  .places => const _PlacesCollectionCard(),
                  .onThisDevice => const _LocalAlbumsCollectionCard(),
                  .memories => const _MemoriesCollectionCard(),
                  .featured => const _FeaturedCollectionCard(),
                  .trips => const _TripsCollectionCard(),
                },
          ],
        ),
      ),
    );
  }
}

class _PeopleCollectionCard extends ConsumerWidget {
  const _PeopleCollectionCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final people = ref.watch(Store.people.all());

    return LayoutBuilder(
      builder: (context, constraints) {
        final isTablet = constraints.maxWidth > 600;
        final widthFactor = isTablet ? 0.25 : 0.5;
        final size = context.width * widthFactor - 20.0;

        return GestureDetector(
          onTap: () => context.pushRoute(const PeopleCollectionRoute()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: size,
                width: size,
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.all(Radius.circular(20)),
                  gradient: LinearGradient(
                    colors: [context.colorScheme.primary.withAlpha(30), context.colorScheme.primary.withAlpha(25)],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: people.widgetWhen(
                  onLoading: () => const Center(child: CircularProgressIndicator()),
                  onData: (people) {
                    return GridView.count(
                      crossAxisCount: 2,
                      padding: const EdgeInsets.all(12),
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                      physics: const NeverScrollableScrollPhysics(),
                      children: people.take(4).map((person) {
                        return CircleAvatar(
                          backgroundImage: RemoteImageProvider(
                            url: getFaceThumbnailUrl(person.id, updatedAt: person.updatedAt),
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text(
                  context.t.people,
                  style: context.textTheme.titleSmall?.copyWith(
                    color: context.colorScheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PlacesCollectionCard extends StatelessWidget {
  const _PlacesCollectionCard();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isTablet = constraints.maxWidth > 600;
        final widthFactor = isTablet ? 0.25 : 0.5;
        final size = context.width * widthFactor - 20.0;

        return GestureDetector(
          onTap: () => context.pushRoute(const PlaceRoute()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: size,
                width: size,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: const BorderRadius.all(Radius.circular(20)),
                    color: context.colorScheme.secondaryContainer.withAlpha(100),
                  ),
                  child: const IgnorePointer(child: PlacesThumbnail()),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text(
                  context.t.places,
                  style: context.textTheme.titleSmall?.copyWith(
                    color: context.colorScheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _LocalAlbumsCollectionCard extends ConsumerWidget {
  const _LocalAlbumsCollectionCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(localAlbumProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isTablet = constraints.maxWidth > 600;
        final widthFactor = isTablet ? 0.25 : 0.5;
        final size = context.width * widthFactor - 20.0;

        return GestureDetector(
          onTap: () => context.pushRoute(const LocalAlbumsRoute()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: size,
                width: size,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: const BorderRadius.all(Radius.circular(20)),
                    gradient: LinearGradient(
                      colors: [context.colorScheme.primary.withAlpha(30), context.colorScheme.primary.withAlpha(25)],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                  child: GridView.count(
                    crossAxisCount: 2,
                    padding: const EdgeInsets.all(12),
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    physics: const NeverScrollableScrollPhysics(),
                    children: albums.when(
                      data: (data) {
                        return data.take(4).map((album) {
                          return LocalAlbumThumbnail(albumId: album.id);
                        }).toList();
                      },
                      error: (_, _) {
                        return [Center(child: Text(context.t.scaffold_body_error_occurred))];
                      },
                      loading: () {
                        return [const Center(child: CircularProgressIndicator())];
                      },
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text(
                  context.t.on_this_device,
                  style: context.textTheme.titleSmall?.copyWith(
                    color: context.colorScheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MemoriesCollectionCard extends ConsumerWidget {
  const _MemoriesCollectionCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) => _PhotosCollectionCard(
    title: context.t.memories,
    photos: ref.watch(memoriesProvider).whenData((memories) => [for (final memory in memories.take(4)) memory.cover]),
    onTap: () => context.pushRoute(const MemoryListRoute()),
  );
}

class _TripsCollectionCard extends ConsumerWidget {
  const _TripsCollectionCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) => _PhotosCollectionCard(
    title: context.t.trips,
    // the middle one says more about a trip than the way there
    photos: ref
        .watch(tripsProvider)
        .whenData((trips) => [for (final trip in trips.take(4)) trip.assets[trip.assets.length ~/ 2]]),
    onTap: () => context.pushRoute(const TripsRoute()),
  );
}

class _FeaturedCollectionCard extends ConsumerWidget {
  const _FeaturedCollectionCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) => _PhotosCollectionCard(
    title: context.t.featured_photos,
    photos: ref.watch(featuredProvider),
    onTap: () => context.pushRoute(const FeaturedRoute()),
  );
}

class _PhotosCollectionCard extends StatelessWidget {
  final String title;
  final AsyncValue<List<BaseAsset>> photos;
  final VoidCallback onTap;

  const _PhotosCollectionCard({required this.title, required this.photos, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isTablet = constraints.maxWidth > 600;
        final widthFactor = isTablet ? 0.25 : 0.5;
        final size = context.width * widthFactor - 20.0;

        return GestureDetector(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: size,
                width: size,
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.all(Radius.circular(20)),
                  gradient: LinearGradient(
                    colors: [context.colorScheme.primary.withAlpha(30), context.colorScheme.primary.withAlpha(25)],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: photos.widgetWhen(
                  onLoading: () => const Center(child: CircularProgressIndicator()),
                  onData: (photos) => GridView.count(
                    crossAxisCount: 2,
                    padding: const EdgeInsets.all(12),
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      for (final photo in photos.take(4))
                        ClipRRect(
                          borderRadius: const BorderRadius.all(Radius.circular(10)),
                          child: Thumbnail.fromAsset(asset: photo),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text(
                  title,
                  style: context.textTheme.titleSmall?.copyWith(
                    color: context.colorScheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _QuickAccessItem {
  final Widget leading;
  final String title;
  final int? count;
  final VoidCallback onTap;

  const _QuickAccessItem({required this.leading, required this.title, this.count, required this.onTap});
}

/// Media Types or Utilities. As in Photos a kind is there as long as it has photos. Favourites, duplicates, the trash and the
/// locked folder have their buttons above and below.
class _KindList extends ConsumerWidget {
  final bool isUtility;

  const _KindList({required this.isUtility});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = ref.watch(photoKindsProvider).valueOrNull ?? const <PhotoKind, int>{};
    final order = ref
        .watch(libraryArrangementProvider)
        .inOrder(
          isUtility ? LibraryList.utilities : LibraryList.mediaTypes,
          PhotoKind.values.where((kind) => kind.isUtility == isUtility),
        );
    final items = [
      for (final kind in order)
        if (counts.containsKey(kind))
          _QuickAccessItem(
            leading: Icon(kind.icon, size: 26),
            title: kind.title(context),
            count: counts[kind],
            onTap: () async {
              await context.pushRoute(CategoryRoute(kind: kind));
              // its last photo may be gone, and others were looked at
              if (context.mounted) {
                ref.invalidate(photoKindsProvider);
              }
            },
          ),
    ];
    return _TitledList(
      section: isUtility ? .utilities : .mediaTypes,
      title: isUtility ? context.t.utilities : context.t.media_types,
      items: items,
    );
  }
}

/// The devices in this library. With one alone there is nothing to choose.
class _DeviceList extends ConsumerWidget {
  const _DeviceList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(thisDeviceProvider).valueOrNull?.choices ?? const <DeviceOfPhotos>[];
    return _TitledList(
      section: .devices,
      title: context.t.devices,
      items: [
        if (devices.length > 1)
          for (final device in devices)
            _QuickAccessItem(
              leading: Icon(device.isMine ? Icons.smartphone_rounded : Icons.devices_rounded, size: 26),
              title: device.name,
              onTap: () => context.pushRoute(DevicePhotosRoute(id: device.id, name: device.name)),
            ),
      ],
    );
  }
}

/// The title of a section. A tap folds the section, as the arrow says.
class _SectionTitle extends ConsumerWidget {
  final LibrarySection section;
  final String title;

  const _SectionTitle({required this.section, required this.title});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFolded = ref.watch(libraryArrangementProvider.select((library) => library.folded.contains(section.name)));
    return InkWell(
      onTap: () => ref.read(libraryArrangementProvider.notifier).fold(section, !isFolded),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 20, 4),
        child: Semantics(
          expanded: !isFolded,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: context.textTheme.titleSmall?.copyWith(
                    color: context.colorScheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Icon(isFolded ? Icons.expand_more_rounded : Icons.expand_less_rounded, size: 22),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row of small pictures that can be folded. Takes no space while there is nothing in it.
class _CoverRow extends ConsumerWidget {
  final LibrarySection section;
  final String title;
  final int count;
  final Widget Function(int index) tile;

  const _CoverRow({required this.section, required this.title, required this.count, required this.tile});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFolded = ref.watch(libraryArrangementProvider.select((library) => library.folded.contains(section.name)));
    return SliverToBoxAdapter(
      child: count == 0
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SectionTitle(section: section, title: title),
                if (!isFolded)
                  SizedBox(
                    height: 134,
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(16, 6, 6, 0),
                      itemCount: count,
                      itemBuilder: (_, index) => tile(index),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _PinnedRow extends ConsumerWidget {
  const _PinnedRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pins = pinsOf(context, ref);
    return _CoverRow(
      section: .pinned,
      title: context.t.pinned,
      count: pins.length,
      tile: (index) => _PinTile(key: ValueKey(pins[index].key), pin: pins[index]),
    );
  }
}

class _PinTile extends ConsumerWidget {
  final LibraryPin pin;

  const _PinTile({super.key, required this.pin});

  @override
  Widget build(BuildContext context, WidgetRef ref) => CoverTile(
    title: pin.title,
    cover: switch (pin) {
      LibraryPin(:final kind?) => ref.watch(kindCoverProvider(kind)).valueOrNull,
      LibraryPin(album: RemoteAlbum(:final thumbnailAssetId?)) =>
        ref.watch(albumCoverProvider(thumbnailAssetId)).valueOrNull,
      LibraryPin(card: .memories) => ref.watch(memoriesProvider).valueOrNull?.firstOrNull?.cover,
      LibraryPin(card: .featured) => ref.watch(featuredProvider).valueOrNull?.firstOrNull,
      LibraryPin(card: .trips) => ref.watch(tripsProvider).valueOrNull?.firstOrNull?.assets.firstOrNull,
      _ => null,
    },
    icon: pin.icon,
    onTap: () => context.pushRoute(pin.route),
    onLongPress: () => showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.push_pin_outlined),
          title: Text(context.t.unpin),
          subtitle: Text(pin.title),
          onTap: () {
            ref.read(libraryArrangementProvider.notifier).unpin(pin.key);
            Navigator.of(sheet).pop();
          },
        ),
      ),
    ),
  );
}

class _RecentDays extends ConsumerWidget {
  const _RecentDays();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final days = ref.watch(recentDaysProvider).valueOrNull ?? const <TimeBucket>[];
    return _CoverRow(
      section: .recentDays,
      title: context.t.recent_days,
      count: days.length,
      tile: (index) => _DayTile(key: ValueKey(days[index].date), day: days[index]),
    );
  }
}

class _DayTile extends ConsumerWidget {
  final TimeBucket day;

  const _DayTile({super.key, required this.day});

  @override
  Widget build(BuildContext context, WidgetRef ref) => CoverTile(
    title: dayName(context, day.date),
    cover: ref.watch(dayCoverProvider(day)).valueOrNull,
    icon: Icons.photo_outlined,
    onTap: () => context.pushRoute(DayRoute(day: day.date)),
  );
}

/// Takes no space while there is nothing in it
class _TitledList extends ConsumerWidget {
  final LibrarySection section;
  final String title;
  final List<_QuickAccessItem> items;

  const _TitledList({required this.section, required this.title, required this.items});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFolded = ref.watch(libraryArrangementProvider.select((library) => library.folded.contains(section.name)));
    if (items.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: _SectionTitle(section: section, title: title),
        ),
        if (!isFolded) _QuickAccessList(items: items, bottom: 0),
      ],
    );
  }
}

class _QuickAccessButtonList extends StatelessWidget {
  const _QuickAccessButtonList();

  @override
  Widget build(BuildContext context) {
    final items = [
      _QuickAccessItem(
        leading: const Icon(Icons.folder_outlined, size: 26),
        title: context.t.folders,
        onTap: () => context.pushRoute(FolderRoute()),
      ),
    ];
    return _QuickAccessList(items: items, bottom: 0);
  }
}

class _QuickAccessList extends StatelessWidget {
  final List<_QuickAccessItem> items;
  final double bottom;

  const _QuickAccessList({required this.items, required this.bottom});

  static const _tileRadius = 20.0;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: EdgeInsets.only(left: 16, top: 12, right: 16, bottom: bottom),
      sliver: SliverToBoxAdapter(
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: context.colorScheme.onSurface.withAlpha(10), width: 1),
            borderRadius: const BorderRadius.all(Radius.circular(_tileRadius)),
            gradient: LinearGradient(
              colors: [
                context.colorScheme.primary.withAlpha(10),
                context.colorScheme.primary.withAlpha(15),
                context.colorScheme.primary.withAlpha(20),
              ],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
          child: ListView.builder(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              final isFirst = index == 0;
              final isLast = index == items.length - 1;
              return ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(isFirst ? _tileRadius : 0),
                    topRight: Radius.circular(isFirst ? _tileRadius : 0),
                    bottomLeft: Radius.circular(isLast ? _tileRadius : 0),
                    bottomRight: Radius.circular(isLast ? _tileRadius : 0),
                  ),
                ),
                leading: item.leading,
                title: Text(item.title, style: context.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500)),
                trailing: item.count == null ? null : Text('${item.count}', style: context.textTheme.bodyMedium),
                onTap: item.onTap,
              );
            },
          ),
        ),
      ),
    );
  }
}
