import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Captions that are not in Drime yet: of photos that were not backed up when somebody wrote them, and those that could
/// not be saved at that moment. They go along as soon as Drime has the photo.
class WaitingCaptionEntity extends Table with DriftDefaultsMixin {
  const WaitingCaptionEntity();

  /// The photo on this phone, or in Drime if it is there
  TextColumn get assetId => text()();

  /// Known once the file was read; finds the photo in Drime when its file has left the phone
  TextColumn get checksum => text().nullable()();

  TextColumn get caption => text()();

  @override
  Set<Column> get primaryKey => {assetId};
}
