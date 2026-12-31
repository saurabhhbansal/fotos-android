import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/user.provider.dart';

/// `title` is null when neither town nor country are known. The photos are sorted, oldest first.
typedef Trip = ({String? title, List<BaseAsset> assets});

/// Newest first
final tripsProvider = FutureProvider.autoDispose<List<Trip>>((ref) async {
  if (ref.watch(currentUserProvider) == null) {
    return const [];
  }
  final db = ref.watch(driftProvider);
  final follow = followLibrary(ref);
  final found = await DrimeService.instance.trips();
  final photos = await photosByName(db, [for (final trip in found) ...trip.photos]);
  final leftOut = await db.remoteAssetRepository.getLeftOut();
  final trips = [
    for (final trip in found)
      if ([
            for (final name in trip.photos)
              if (photos[name] case final photo? when !leftOut.contains(name)) photo,
          ]
          case final List<BaseAsset> assets when assets.isNotEmpty)
        (title: trip.title, assets: assets),
  ];
  follow([
    for (final trip in trips)
      for (final asset in trip.assets) photoName(asset),
  ]);
  return trips;
});
