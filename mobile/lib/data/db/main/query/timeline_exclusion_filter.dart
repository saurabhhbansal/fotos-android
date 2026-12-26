import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';

/// Leaves out the photos of albums that are excluded from All Photos. For the main timeline and everything the app picks
/// by itself, such as memories. One excluded album is enough, whatever other albums a photo is in.
extension TimelineExclusion on Drift {
  Expression<bool> isRemoteAssetInTimeline($RemoteAssetEntityTable asset) =>
      asset.id.isNotInQuery(selectOnly(excludedRemoteAsset)..addColumns([excludedRemoteAsset.assetId]));

  Expression<bool> isLocalAssetInTimeline($LocalAssetEntityTable asset) =>
      asset.id.isNotInQuery(selectOnly(excludedLocalAsset)..addColumns([excludedLocalAsset.assetId]));
}
