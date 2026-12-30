import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Contents of this phone that Drime has had, each with the item it was, filled by triggers in `backed_up_asset.drift`.
/// What was deleted in Drime since is not sent again by itself. Only this phone knows it: it stays when somebody signs out,
/// so each row says whose it is, and there is no reference to the item in Drime, which can be gone.
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_backed_up_asset_remote ON backed_up_asset_entity (remote_id)')
class BackedUpAssetEntity extends Table with DriftDefaultsMixin {
  const BackedUpAssetEntity();

  TextColumn get accountId => text()();

  TextColumn get checksum => text()();

  TextColumn get remoteId => text()();

  @override
  Set<Column> get primaryKey => {accountId, checksum};
}
