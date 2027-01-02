import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/datetime_clamp_type.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Contents that came back onto this phone from Drime, by Download or Restore Originals. Free Up Space leaves them alone
/// for a while (`KeptAssetRepository.rest`, as `SaveToDevice.rest` of the iPhone app). Like [FreedAssetEntity], only this
/// phone knows it, so each row says whose it is.
class KeptAssetEntity extends Table with DriftDefaultsMixin {
  const KeptAssetEntity();

  TextColumn get accountId => text()();

  TextColumn get checksum => text()();

  DateTimeColumn get keptAt => customType(clampedDateTime)();

  @override
  Set<Column> get primaryKey => {accountId, checksum};
}
