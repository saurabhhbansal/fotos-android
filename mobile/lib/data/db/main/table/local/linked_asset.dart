import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Photos of a phone folder that were already in the album made for it. One that is no longer in there was taken out, and
/// is not put back.
class LinkedAssetEntity extends Table with DriftDefaultsMixin {
  const LinkedAssetEntity();

  /// The folder on this phone
  TextColumn get albumId => text()();

  TextColumn get checksum => text()();

  @override
  Set<Column> get primaryKey => {albumId, checksum};
}
