import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Photos of this phone that somebody put into an album before Drime had them. They join it as soon as they are backed
/// up, whoever sends them. There is no reference to the album: a sync from the start empties the albums for a moment.
class AlbumWishEntity extends Table with DriftDefaultsMixin {
  const AlbumWishEntity();

  TextColumn get albumId => text()();

  TextColumn get assetId => text()();

  /// Known once the file was read; finds the photo in Drime when its file has left the phone
  TextColumn get checksum => text().nullable()();

  @override
  Set<Column> get primaryKey => {albumId, assetId};
}
