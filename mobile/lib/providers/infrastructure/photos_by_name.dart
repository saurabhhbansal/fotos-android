import 'package:collection/collection.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';

/// The photos that the server in the app names: those in Drime, and those that are only on this phone
/// ([SmartIndex.phoneId]). What was hidden or deleted meanwhile is missing.
Future<Map<String, BaseAsset>> photosByName(Drift db, Iterable<String> names) async {
  final ids = names.toSet();
  return {
    // SQLite takes no more than 32,766 of them at once
    for (final some in ids.whereNot(SmartIndex.isPhoneId).slices(10000))
      for (final photo in await db.remoteAssetRepository.getVisible(some)) photo.id: photo,
    if (ids.any(SmartIndex.isPhoneId)) ...await db.localAssetRepository.getOnlyHere(ids.where(SmartIndex.isPhoneId)),
  };
}

/// What the server calls a photo
String photoName(BaseAsset photo) => switch (photo) {
  RemoteAsset(:final id) => id,
  LocalAsset(:final remoteAssetId?) => remoteAssetId,
  LocalAsset(:final id, :final checksum) => checksum == null ? id : SmartIndex.phoneId(checksum),
};
