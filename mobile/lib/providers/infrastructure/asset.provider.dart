import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/drime/phone_details.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/repositories/asset_api.repository.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';

final assetServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return AssetService(
    remoteRepository: db.remoteAssetRepository,
    exifRepository: db.remoteExifRepository,
    localRepository: db.localAssetRepository,
    apiRepository: ref.watch(assetApiRepositoryProvider),
    mediaRepository: ref.watch(assetMediaRepositoryProvider),
    trashedLocalRepository: db.trashedLocalAssetRepository,
    phoneDetails: PhoneDetails(ref.watch(storageRepositoryProvider)),
  );
});

/// The towns with photos, each with its latest one
final placesProvider = FutureProvider.autoDispose<List<(String, BaseAsset)>>((ref) async {
  final user = ref.watch(currentUserProvider.select((user) => user?.id));
  if (user == null) {
    return const [];
  }
  final db = ref.watch(driftProvider);
  followLibrary(ref);
  final places = await ref.watch(assetServiceProvider).getPlaces(user);
  final photos = await photosByName(db, places.map((place) => place.$2));
  return [
    for (final (city, name) in places)
      if (photos[name] case final photo?) (city, photo),
  ];
});
