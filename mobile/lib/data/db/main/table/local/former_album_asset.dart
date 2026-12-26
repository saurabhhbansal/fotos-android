import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// The phone albums that files no longer on the phone were in, filled by triggers in `timeline_exclusion.drift`.
/// A photo freed from the phone is only in the cloud then, but still belongs to the album it was in.
///
/// There is no reference to the album, because Android drops an album once its last file is gone.
@TableIndex.sql(
  'CREATE INDEX IF NOT EXISTS idx_former_local_album_asset_checksum ON former_local_album_asset_entity (checksum)',
)
class FormerLocalAlbumAssetEntity extends Table with DriftDefaultsMixin {
  const FormerLocalAlbumAssetEntity();

  TextColumn get albumId => text()();

  TextColumn get checksum => text()();

  @override
  Set<Column> get primaryKey => {albumId, checksum};
}
