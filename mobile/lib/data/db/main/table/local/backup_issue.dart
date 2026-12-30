import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/local/backup_issue.drift.dart';
import 'package:immich_mobile/data/db/util/datetime_clamp_type.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';
import 'package:immich_mobile/domain/models/backup_rules.dart';

/// Photos of this phone whose backup failed ([BackupIssue]), known to the app and to the backup in the background
class BackupIssueEntity extends Table with DriftDefaultsMixin {
  const BackupIssueEntity();

  TextColumn get assetId => text().references(LocalAssetEntity, #id, onDelete: KeyAction.cascade)();

  IntColumn get kind => intEnum<BackupIssueKind>()();

  TextColumn get reason => text()();

  IntColumn get attempts => integer()();

  DateTimeColumn get last => customType(clampedDateTime)();

  @override
  Set<Column> get primaryKey => {assetId};
}

extension BackupIssueEntityDataDomainExtension on BackupIssueEntityData {
  BackupIssue toDto() => BackupIssue(kind: kind, reason: reason, attempts: attempts, last: last);
}
