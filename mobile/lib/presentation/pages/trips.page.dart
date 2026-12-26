import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/common/large_leading_tile.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/infrastructure/trips.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

@RoutePage()
class TripsPage extends ConsumerWidget {
  const TripsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(title: Text(context.t.trips)),
      body: switch (ref.watch(tripsProvider)) {
        AsyncData(value: final trips) when trips.isEmpty => _Note(context.t.trips_empty),
        AsyncData(value: final trips) => ListView.builder(
          itemCount: trips.length,
          itemBuilder: (_, index) => _TripTile(trip: trips[index]),
        ),
        AsyncError() => _Note(context.t.trips_error),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _Note extends StatelessWidget {
  final String text;

  const _Note(this.text);

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(text, textAlign: TextAlign.center, style: context.textTheme.bodyLarge),
    ),
  );
}

class _TripTile extends StatelessWidget {
  final Trip trip;

  const _TripTile({required this.trip});

  @override
  Widget build(BuildContext context) {
    // the middle one says more about a trip than the way there
    final cover = trip.assets[trip.assets.length ~/ 2];
    final dates = DateRangeFormatting.formatDateRange(
      trip.assets.first.createdAt.toLocal(),
      trip.assets.last.createdAt.toLocal(),
    );
    final title = trip.title ?? context.t.trip;

    return LargeLeadingTile(
      onTap: () => context.pushRoute(TripRoute(title: title, assets: trip.assets)),
      title: Text(title, style: context.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w500)),
      subtitle: Text('$dates • ${context.t.items_count(count: trip.assets.length)}'),
      leading: ClipRRect(
        borderRadius: const BorderRadius.all(Radius.circular(20)),
        child: SizedBox(
          width: 80,
          height: 80,
          child: Thumbnail.remote(remoteId: cover.id, fit: BoxFit.cover, thumbhash: cover.thumbHash ?? ''),
        ),
      ),
    );
  }
}

@RoutePage()
class TripPage extends StatelessWidget {
  final String title;
  final List<RemoteAsset> assets;

  const TripPage({super.key, required this.title, required this.assets});

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        timelineServiceProvider.overrideWith((ref) {
          final service = ref.watch(timelineFactoryProvider).fromAssetsWithBuckets(assets, TimelineOrigin.place);
          ref.onDispose(service.dispose);
          return service;
        }),
      ],
      child: Timeline(appBar: MesmerizingSliverAppBar(title: title)),
    );
  }
}
