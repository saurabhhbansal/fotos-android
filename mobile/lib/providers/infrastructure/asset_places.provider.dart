import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/asset_places.model.dart';
import 'package:immich_mobile/domain/services/asset_places.service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';

final assetPlacesServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return AssetPlacesService(db.remoteAssetRepository, db.freedAssetRepository, ref.watch(storageRepositoryProvider));
});

final assetPlacesProvider = FutureProvider.autoDispose.family<AssetPlaces?, BaseAsset>(
  (ref, asset) => ref.watch(assetPlacesServiceProvider).of(asset, userId: ref.watch(currentUserProvider)?.id),
);
