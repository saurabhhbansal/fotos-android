import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/datetime_clamp_type.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// A date or place that somebody gave to a photo before Drime had it. This phone shows it right away; it goes to Drime
/// as soon as the photo is there. The file itself is not changed.
class WaitingChangeEntity extends Table with DriftDefaultsMixin {
  const WaitingChangeEntity();

  /// The photo on this phone
  TextColumn get assetId => text()();

  /// Known once the file was read; finds the photo in Drime when its file has left the phone
  TextColumn get checksum => text().nullable()();

  DateTimeColumn get createdAt => customType(clampedDateTime).nullable()();

  /// The day in the timeline that belongs to it
  TextColumn get groupDate => text().nullable()();

  /// As it is sent, with the time zone
  TextColumn get newDate => text().nullable()();

  RealColumn get latitude => real().nullable()();

  RealColumn get longitude => real().nullable()();

  @override
  Set<Column> get primaryKey => {assetId};
}
