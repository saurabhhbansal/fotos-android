import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Photos that were hidden before Drime had them, by their content: they are in the locked folder right away, and stay
/// there after a new start and when the gallery is read again. As soon as Drime has one, only what it says counts.
class HiddenHereEntity extends Table with DriftDefaultsMixin {
  const HiddenHereEntity();

  TextColumn get checksum => text()();

  @override
  Set<Column> get primaryKey => {checksum};
}
