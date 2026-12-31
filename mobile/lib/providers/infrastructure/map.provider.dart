import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/domain/services/map.service.dart';
import 'package:immich_mobile/presentation/widgets/map/map.state.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

final mapServiceProvider = Provider<MapService>(
  (ref) {
    final user = ref.watch(currentUserProvider);
    if (user == null) {
      throw Exception('User must be logged in to access map');
    }

    final users = ref.watch(mapStateProvider).withPartners
        ? ref.watch(timelineUsersProvider).valueOrNull ?? [user.id]
        : [user.id];

    final mapFactory = MapFactory(mapRepository: ref.watch(driftProvider).mapRepository);
    final mapService = mapFactory.photos(users, ref.watch(mapStateProvider).toOptions());
    return mapService;
  },
  // Empty dependencies to inform the framework that this provider
  // might be used in a ProviderScope
  dependencies: const [],
);

/// Where most of the photos are, whatever the map is limited to
final mapStartProvider = FutureProvider.autoDispose<LatLng?>((ref) async {
  final user = ref.watch(currentUserProvider.select((user) => user?.id));
  if (user == null) {
    return null;
  }
  const nowhere = LatLng(0, 0);
  return MapFactory(mapRepository: ref.watch(driftProvider).mapRepository).photos(
    [user],
    TimelineMapOptions(
      bounds: LatLngBounds(southwest: nowhere, northeast: nowhere),
    ),
  ).getStart();
});
