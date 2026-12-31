import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Which photos are screenshots, portraits and so on, for the filters of All Photos. Worked out from the names, folders
/// and cameras of the photos (`CategoryRules`), and again when the library changes: it can always be made anew.
class PhotoKindEntity extends Table with DriftDefaultsMixin {
  const PhotoKindEntity();

  /// The checksum of the photo, or its ID on this phone while it was not read
  TextColumn get photo => text()();

  TextColumn get kind => text()();

  @override
  Set<Column> get primaryKey => {kind, photo};
}
