import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Camera and place of the photos that are only on this phone, read from their files (`PhoneDetails`): Android does not
/// know them. It can always be read again.
class PhoneDetailEntity extends Table with DriftDefaultsMixin {
  const PhoneDetailEntity();

  TextColumn get checksum => text()();

  /// Of the file, or what somebody chose instead (`WaitingChangeEntity`)
  RealColumn get latitude => real().nullable()();

  RealColumn get longitude => real().nullable()();

  TextColumn get city => text().nullable()();

  TextColumn get make => text().nullable()();

  TextColumn get model => text().nullable()();

  TextColumn get lens => text().nullable()();

  TextColumn get codec => text().nullable()();

  BoolColumn get isSpatial => boolean().withDefault(const Constant(false))();

  /// False when no sense could be made of the file
  BoolColumn get isRead => boolean()();

  @override
  Set<Column> get primaryKey => {checksum};
}
