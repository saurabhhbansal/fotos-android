import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/domain/utils/nearby.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

/// The photos taken near a place, from the details of one of them. Hidden photos are not among them, as on the map.
@RoutePage()
class NearbyPhotosPage extends StatelessWidget {
  final double latitude;
  final double longitude;

  const NearbyPhotosPage({super.key, required this.latitude, required this.longitude});

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      timelineServiceProvider.overrideWith((ref) {
        final user = ref.watch(currentUserProvider);
        if (user == null) {
          throw Exception('User must be logged in to view photos nearby');
        }
        final options = TimelineMapOptions(bounds: nearbyBounds(latitude, longitude));
        final timeline = ref
            .watch(timelineFactoryProvider)
            .geographicMap([user.id], () => options, const Stream.empty());
        ref.onDispose(timeline.dispose);
        return timeline;
      }),
    ],
    child: Timeline(appBar: MesmerizingSliverAppBar(title: context.t.photos_nearby)),
  );
}
