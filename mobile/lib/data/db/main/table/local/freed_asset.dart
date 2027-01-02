import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/table/local/freed_asset.drift.dart';
import 'package:immich_mobile/data/db/util/datetime_clamp_type.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';

/// What left this phone because Drime has it ([FreedAsset]). Only this phone knows it: it stays when somebody signs out,
/// so each row says whose it is, and there is no reference to the item in Drime, which is listed anew after signing in.
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_freed_asset_remote ON freed_asset_entity (remote_id)')
class FreedAssetEntity extends Table with DriftDefaultsMixin {
  const FreedAssetEntity();

  TextColumn get accountId => text()();

  TextColumn get id => text()();

  TextColumn get remoteId => text()();

  TextColumn get checksum => text()();

  TextColumn get name => text()();

  TextColumn get albumId => text().nullable()();

  TextColumn get albumName => text().nullable()();

  DateTimeColumn get takenAt => customType(clampedDateTime)();

  DateTimeColumn get freedAt => customType(clampedDateTime).nullable()();

  TextColumn get copyId => text().nullable()();

  IntColumn get copySize => integer().nullable()();

  /// What Hide took off this phone, and what comes back when the photo is shown again. null: Hide had no part in it.
  IntColumn get hidden => intEnum<HiddenForm>().nullable()();

  /// A small copy is still to take its place: it was not made or saved yet when the photo left.
  BoolColumn get copyDue => boolean().nullable()();

  @override
  Set<Column> get primaryKey => {accountId, id};
}

extension FreedAssetEntityDataDomainExtension on FreedAssetEntityData {
  FreedAsset toDto() => FreedAsset(
    id: id,
    remoteId: remoteId,
    checksum: checksum,
    name: name,
    albumId: albumId,
    albumName: albumName,
    takenAt: takenAt,
    freedAt: freedAt,
    copyId: copyId,
    copySize: copySize,
    hidden: hidden,
    copyDue: copyDue ?? false,
  );
}
