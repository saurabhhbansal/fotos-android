import 'dart:isolate';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/trip_rules.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
import 'package:immich_mobile/providers/user.provider.dart';

/// `title` is null when neither town nor country are known. The photos are sorted, oldest first.
typedef Trip = ({String? title, List<RemoteAsset> assets});

/// Newest first
final tripsProvider = FutureProvider.autoDispose<List<Trip>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) {
    return const [];
  }
  final follow = followLibrary(ref);
  final photos = await ref.watch(driftProvider).remoteAssetRepository.getPlacedAssets(user.id);
  final found = await _find([
    for (final photo in photos)
      (date: photo.asset.createdAt, lat: photo.lat, lon: photo.lon, city: photo.city, country: photo.country),
  ]);
  final trips = [
    for (final trip in found) (title: trip.title, assets: [for (final i in trip.shots) photos[i].asset]),
  ];
  follow([
    for (final trip in trips)
      for (final asset in trip.assets) asset.id,
  ]);
  return trips;
});

// (on its own, so that nothing but the photos goes to the other isolate)
Future<List<({List<int> shots, String? title})>> _find(List<TripShot> shots) =>
    Isolate.run(() => TripRules.trips(shots));
