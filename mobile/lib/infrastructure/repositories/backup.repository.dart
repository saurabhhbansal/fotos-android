import 'dart:async';

import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/album_asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/backup_issue.dart';
import 'package:immich_mobile/data/db/main/table/local/backup_issue.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_rules.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/infrastructure/repositories/backup.repository.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';

@DriftAccessor()
class BackupRepository extends DatabaseAccessor<Drift> with $BackupRepositoryMixin {
  BackupRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  JoinedSelectStatement<$LocalAlbumAssetEntityTable, LocalAlbumAssetEntityData> _getExcludedSubquery() {
    return _db.localAlbumAssetEntity.selectOnly()
      ..addColumns([_db.localAlbumAssetEntity.assetId])
      ..join([
        innerJoin(
          _db.localAlbumEntity,
          _db.localAlbumAssetEntity.albumId.equalsExp(_db.localAlbumEntity.id),
          useColumns: false,
        ),
      ])
      ..where(_db.localAlbumEntity.backupSelection.equalsValue(BackupSelection.excluded));
  }

  /// Returns all backup-related counts in a single query.
  ///
  /// - total:     number of distinct assets in selected albums, excluding those that are also in excluded albums
  /// - backup:    number of those assets that already exist on the server for [userId]
  /// - remainder: number of those assets that do not yet exist on the server for [userId]
  ///              (includes processing), nor probably do by their name
  /// - processing: number of those assets that are still preparing/have a null checksum
  ///
  /// Unsupported assets that are not on the server are left out, and what was deleted there ([watchDeletedInDrime]).
  Future<({int total, int remainder, int processing})> getAllCounts(String userId) async {
    // (a small copy without its original is shown, but it is not the original)
    const sql =
        '''
        SELECT
        COUNT(*) AS total_count,
        COUNT(*) FILTER (WHERE lae.checksum IS NULL) AS processing_count,
        COUNT(*) FILTER (
            WHERE rae.id IS NULL AND lae.id NOT IN (SELECT asset_id FROM assumed_local_asset)
        ) AS remainder_count
        FROM local_asset_entity lae
        LEFT JOIN main.remote_asset_entity rae
            ON lae.checksum = rae.checksum AND rae.owner_id = ?1
        WHERE EXISTS (
            SELECT 1
            FROM local_album_asset_entity laa
            INNER JOIN main.local_album_entity la on laa.album_id = la.id
            WHERE laa.asset_id = lae.id
                AND la.backup_selection = ?2
        )
        AND (lae.unsupported = 0 OR rae.id IS NOT NULL)
        AND lae.name NOT LIKE '%${SmallCopies.marker}%'
        AND (rae.id IS NOT NULL OR NOT EXISTS (
            SELECT 1 FROM backed_up_asset_entity bu WHERE bu.account_id = ?1 AND bu.checksum = lae.checksum
        ))
        AND NOT EXISTS (
            SELECT 1
            FROM local_album_asset_entity laa
            INNER JOIN main.local_album_entity la on laa.album_id = la.id
            WHERE laa.asset_id = lae.id
                AND la.backup_selection = ?3
        );
      ''';

    final row = await _db
        .customSelect(
          sql,
          variables: [
            Variable.withString(userId),
            Variable.withInt(BackupSelection.selected.index),
            Variable.withInt(BackupSelection.excluded.index),
          ],
          readsFrom: {
            _db.localAlbumAssetEntity,
            _db.localAlbumEntity,
            _db.localAssetEntity,
            _db.remoteAssetEntity,
            _db.backedUpAssetEntity,
            _db.likelySameAssetEntity,
          },
        )
        .getSingle();

    final data = row.data;
    return (
      total: (data['total_count'] as int?) ?? 0,
      remainder: (data['remainder_count'] as int?) ?? 0,
      processing: (data['processing_count'] as int?) ?? 0,
    );
  }

  /// The photos of this account in Drime, without those in the trash and the locked folder
  Future<int> countInDrime(String userId) => _db.remoteAssetEntity
      .count(
        where: (row) =>
            row.ownerId.equals(userId) & row.deletedAt.isNull() & row.visibility.equalsValue(AssetVisibility.timeline),
      )
      .getSingle();

  /// Whether any folder of this phone was chosen for the backup
  Future<bool> hasSelection() async {
    final chosen = _db.localAlbumEntity.count(
      where: (row) => row.backupSelection.equalsValue(BackupSelection.selected),
    );
    return await chosen.getSingle() > 0;
  }

  /// What the backup sends. Not what Drime has had already: it was deleted there.
  Future<List<LocalAsset>> getCandidates(String userId, {bool onlyHashed = true}) {
    final query = _notInDrime(userId, wasThere: false);
    if (onlyHashed) {
      query.where((lae) => lae.checksum.isNotNull());
    }

    return query.map((localAsset) => localAsset.toDto()).get();
  }

  /// Photos of the backed up folders that were in Drime and were deleted there, on another device or on its website. They
  /// are only on this phone now, and sent again only by hand.
  Stream<List<LocalAsset>> watchDeletedInDrime(String userId) =>
      _notInDrime(userId, wasThere: true).map((localAsset) => localAsset.toDto()).watch();

  /// Whether the backup sends this one, now that its content is known
  Future<bool> isCandidate(String userId, String assetId) async {
    final query = _notInDrime(userId, wasThere: false)..where((lae) => lae.id.equals(assetId));
    return await query.getSingleOrNull() != null;
  }

  Future<Map<String, BackupIssue>> getIssues() async => {
    for (final row in await _db.backupIssueEntity.select().get()) row.assetId: row.toDto(),
  };

  /// What could not be backed up and is still missing in Drime, the last one tried first
  Stream<List<({LocalAsset asset, BackupIssue issue})>> watchIssues(String userId) {
    final issue = _db.backupIssueEntity;
    final query = _notInDrime(userId, wasThere: false, withUnsupported: true).join([
      innerJoin(issue, issue.assetId.equalsExp(_db.localAssetEntity.id)),
    ])..orderBy([OrderingTerm.desc(issue.last)]);
    return query
        .map((row) => (asset: row.readTable(_db.localAssetEntity).toDto(), issue: row.readTable(issue).toDto()))
        .watch();
  }

  /// The backup in the background may have written some: whoever watches them looks again.
  void refreshIssues() => _db.notifyUpdates({TableUpdate.onTable(_db.backupIssueEntity)});

  Future<void> addIssue(String assetId, BackupIssueKind kind, String reason) => _db.transaction(() async {
    // gone from the phone in the meantime: nothing to say about it
    if (await (_db.localAssetEntity.select()..where((row) => row.id.equals(assetId))).getSingleOrNull() == null) {
      return;
    }
    final issue = _db.backupIssueEntity;
    final before = await (issue.select()..where((row) => row.assetId.equals(assetId))).getSingleOrNull();
    await issue.insertOnConflictUpdate(
      BackupIssueEntityCompanion.insert(
        assetId: assetId,
        kind: kind,
        reason: reason,
        attempts: (before?.attempts ?? 0) + 1,
        last: DateTime.now(),
      ),
    );
  });

  Future<void> clearIssue(String assetId) =>
      (_db.backupIssueEntity.delete()..where((row) => row.assetId.equals(assetId))).go();

  Future<void> clearIssues() => _db.backupIssueEntity.deleteAll();

  SimpleSelectStatement<$LocalAssetEntityTable, LocalAssetEntityData> _notInDrime(
    String userId, {
    required bool wasThere,
    bool withUnsupported = false,
  }) {
    final selectedAlbumIds = _db.localAlbumEntity.selectOnly(distinct: true)
      ..addColumns([_db.localAlbumEntity.id])
      ..where(_db.localAlbumEntity.backupSelection.equalsValue(BackupSelection.selected));
    final backedUp = _db.backedUpAssetEntity;

    return _db.localAssetEntity.select()
      ..where((lae) {
        final hasBeenThere = existsQuery(
          backedUp.selectOnly()
            ..addColumns([backedUp.checksum])
            ..where(backedUp.accountId.equals(userId) & backedUp.checksum.equalsExp(lae.checksum)),
        );
        return existsQuery(
              _db.localAlbumAssetEntity.selectOnly()
                ..addColumns([_db.localAlbumAssetEntity.assetId])
                ..where(
                  _db.localAlbumAssetEntity.albumId.isInQuery(selectedAlbumIds) &
                      _db.localAlbumAssetEntity.assetId.equalsExp(lae.id),
                ),
            ) &
            notExistsQuery(
              _db.remoteAssetEntity.selectOnly()
                ..addColumns([_db.remoteAssetEntity.checksum])
                ..where(
                  _db.remoteAssetEntity.checksum.equalsExp(lae.checksum) & _db.remoteAssetEntity.ownerId.equals(userId),
                ),
            ) &
            (wasThere ? hasBeenThere : hasBeenThere.not()) &
            lae.name.like('%${SmallCopies.marker}%').not() &
            lae.id.isNotInQuery(_getExcludedSubquery());
      })
      ..where((lae) => withUnsupported ? const Constant(true) : lae.unsupported.equals(false))
      ..orderBy([(localAsset) => OrderingTerm.desc(localAsset.createdAt)]);
  }

  /// The folder an item is filed under in Drime: that of its album. Photos of the camera lie directly in the phone's
  /// folder, as the iPhone app does it with photos in no album. null: directly in the phone's folder.
  Future<String?> getAlbumFolder(String assetId) async {
    final query = _db.localAlbumEntity.select().join([
      innerJoin(
        _db.localAlbumAssetEntity,
        _db.localAlbumAssetEntity.albumId.equalsExp(_db.localAlbumEntity.id),
        useColumns: false,
      ),
    ])..where(_db.localAlbumAssetEntity.assetId.equals(assetId));
    final names = await query.map((row) => row.readTable(_db.localAlbumEntity).name).get();
    names.sort();
    return names.where((name) => !cameraFolders.contains(name.toLowerCase())).firstOrNull;
  }

  /// "Recent" is no folder but everything (`isAll`)
  static const cameraFolders = {'camera', '100andro', '100media', 'recent', 'recents'};

  Future<bool> markIfUnsupported(String assetId, String extension) async {
    // TODO: Move to a base backup service once the upload services are refactored
    final supported = SettingsRepository.instance.appConfig.supportedFileExtensions;
    if (supported == null || supported.contains(extension.toLowerCase())) {
      return false;
    }

    await _db.managers.localAssetEntity
        .filter((e) => e.id.equals(assetId))
        .update((o) => o(unsupported: const Value(true)));
    return true;
  }

  Future<void> clearUnsupported() {
    return _db.managers.localAssetEntity
        .filter((e) => e.unsupported.equals(true))
        .update((o) => o(unsupported: const Value(false)));
  }
}
