import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

/// Photos of this phone that are probably one in Drime, by their name (`SamePhoto`). Only for showing and counting them once
/// until their content is known: nothing may be removed, hidden or deleted because of it.
class LikelySameAssetEntity extends Table with DriftDefaultsMixin {
  const LikelySameAssetEntity();

  TextColumn get assetId => text().references(LocalAssetEntity, #id, onDelete: KeyAction.cascade)();

  /// Not a reference: the items of Drime are listed anew now and then
  TextColumn get remoteId => text()();

  @override
  Set<Column> get primaryKey => {assetId};
}
