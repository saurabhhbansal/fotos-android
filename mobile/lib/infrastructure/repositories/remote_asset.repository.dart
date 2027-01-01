import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/asset/edit.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/waiting_caption.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/waiting_change.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/stack.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/asset_edit.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/models/stack.model.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.drift.dart';
import 'package:immich_mobile/utils/datetime_helpers.dart';
import 'package:immich_mobile/utils/option.dart';
import 'package:maplibre_gl/maplibre_gl.dart' show LatLng;
import 'package:stream_transform/stream_transform.dart';

@DriftAccessor()
class RemoteAssetRepository extends DatabaseAccessor<Drift> with $RemoteAssetRepositoryMixin {
  RemoteAssetRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  SingleOrNullSelectable<RemoteAsset?> _assetSelectable(String id) {
    final query =
        _db.remoteAssetEntity.select().addColumns([_db.localAssetEntity.id]).join([
            leftOuterJoin(
              _db.localAssetEntity,
              _db.remoteAssetEntity.checksum.equalsExp(_db.localAssetEntity.checksum),
              useColumns: false,
            ),
          ])
          ..where(_db.remoteAssetEntity.id.equals(id))
          ..limit(1);

    return query.map((row) {
      final asset = row.readTable(_db.remoteAssetEntity).toDto();
      return asset.copyWith(localId: row.read(_db.localAssetEntity.id));
    });
  }

  /// The photos and videos of [ownerId] that are only in Drime, the newest first: none of this phone has the same
  /// content. Those in the locked folder are not among them.
  Future<List<String>> getDrimeOnlyIds(String ownerId) {
    final (remote, local) = (_db.remoteAssetEntity, _db.localAssetEntity);
    final query = _db.selectOnly(remote)
      ..addColumns([remote.id])
      ..where(
        remote.ownerId.equals(ownerId) &
            remote.deletedAt.isNull() &
            remote.visibility.isInValues(const [AssetVisibility.timeline, AssetVisibility.archive]) &
            notExistsQuery(
              _db.selectOnly(local)
                ..addColumns([local.id])
                ..where(local.checksum.equalsExp(remote.checksum)),
            ),
      )
      ..orderBy([OrderingTerm.desc(remote.createdAt)]);
    return query.map((row) => row.read(remote.id)!).get();
  }

  Stream<RemoteAsset?> watch(String id) {
    return _assetSelectable(id).watchSingleOrNull();
  }

  Stream<Set<String>> watchDeletedAssetIds(Iterable<String> ids, AssetVisibility visibility) {
    final idList = ids.toList(growable: false);
    if (idList.isEmpty) {
      return Stream.value(const <String>{});
    }

    final query = _db.remoteAssetEntity.selectOnly()
      ..addColumns([_db.remoteAssetEntity.id])
      ..where(
        _db.remoteAssetEntity.id.isIn(idList) &
            (_db.remoteAssetEntity.deletedAt.isNotNull() |
                _db.remoteAssetEntity.visibility.equalsValue(visibility).not()),
      );

    return query.map((row) => row.read(_db.remoteAssetEntity.id)!).watch().map((rows) => rows.toSet());
  }

  /// Those of [ids] that are still to be seen, neither deleted nor hidden; anew with every change.
  Stream<Set<String>> watchShown(List<String> ids) => Stream<void>.value(null)
      .merge(_db.tableUpdates(TableUpdateQuery.onTable(_db.remoteAssetEntity)).map<void>((_) {}))
      .asyncMapBuffer((_) => _shown(ids))
      .distinct(const SetEquality<String>().equals);

  Future<Set<String>> _shown(List<String> ids) async {
    final remote = _db.remoteAssetEntity;
    final shown = <String>{};
    for (final slice in ids.slices(kDriftMaxChunk)) {
      final query = remote.selectOnly()
        ..addColumns([remote.id])
        ..where(
          remote.id.isIn(slice) &
              remote.deletedAt.isNull() &
              remote.visibility.equalsValue(AssetVisibility.locked).not(),
        );
      shown.addAll(await query.map((row) => row.read(remote.id)!).get());
    }
    return shown;
  }

  Future<RemoteAsset?> get(String id) {
    return _assetSelectable(id).getSingleOrNull();
  }

  /// Whether this content is an own photo that is shown
  Future<bool> isInLibrary(String userId, String checksum) async {
    final query = _db.remoteAssetEntity.select()
      ..where(
        (row) =>
            row.checksum.equals(checksum) &
            row.ownerId.equals(userId) &
            row.deletedAt.isNull() &
            row.visibility.equalsValue(AssetVisibility.timeline),
      )
      ..limit(1);
    return await query.getSingleOrNull() != null;
  }

  Future<List<RemoteAsset>> getAllDebugForChecksum(String checksum) {
    final query = _db.remoteAssetEntity.select()..where((row) => row.checksum.equals(checksum));

    return query.map((row) => row.toDto()).get();
  }

  /// Those of [ids] that can be seen without unlocking anything, oldest first
  Future<List<RemoteAsset>> getVisible(List<String> ids) {
    final query = _db.remoteAssetEntity.select()
      ..where((row) => row.id.isIn(ids) & row.deletedAt.isNull() & row.visibility.equalsValue(AssetVisibility.timeline))
      ..orderBy([(row) => OrderingTerm.asc(row.createdAt)]);
    return query.map((row) => row.toDto()).get();
  }

  /// Which of these are neither hidden nor deleted: now, and again after every change
  Stream<Set<String>> watchVisible(Iterable<String> ids) {
    final all = ids.toSet().toList(growable: false);
    return Stream<void>.value(
      null,
    ).merge(watchLibrary()).asyncMapBuffer((_) => _visible(all)).distinct(const SetEquality<String>().equals);
  }

  Future<Set<String>> _visible(List<String> ids) async {
    final asset = _db.remoteAssetEntity;
    final isShown = asset.deletedAt.isNull() & asset.visibility.equalsValue(AssetVisibility.timeline);
    final (inDrime, here) = (ids.whereNot(SmartIndex.isPhoneId), ids.where(SmartIndex.isPhoneId));
    final checksums = here.map(SmartIndex.checksumOf);
    final only = _db.phoneOnlyAsset;
    return {
      // SQLite takes no more than 32,766 of them at once
      for (final some in inDrime.slices(10000))
        ...await (asset.selectOnly()
              ..addColumns([asset.id])
              ..where(asset.id.isIn(some) & isShown))
            .map((row) => row.read(asset.id)!)
            .get(),
      // those that are only on this phone, also when they got into Drime meanwhile
      for (final some in here.slices(10000))
        ...await (_db.selectOnly(only)
              ..addColumns([only.faceAssetId])
              ..where(only.faceAssetId.isIn(some)))
            .map((row) => row.read(only.faceAssetId)!)
            .get(),
      for (final some in checksums.slices(10000))
        ...await (asset.selectOnly()
              ..addColumns([asset.checksum])
              ..where(asset.checksum.isIn(some) & isShown))
            .map((row) => SmartIndex.phoneId(row.read(asset.checksum)!))
            .get(),
    };
  }

  /// The photos in Drime and on this phone
  Stream<void> watchLibrary() => _db
      .tableUpdates(
        TableUpdateQuery.onAllTables([
          _db.remoteAssetEntity,
          _db.remoteExifEntity,
          _db.localAssetEntity,
          _db.hiddenHereEntity,
          _db.phoneDetailEntity,
          // (one can be excluded from All Photos)
          _db.remoteAlbumEntity,
          _db.localAlbumEntity,
        ]),
      )
      .map<void>((_) {});

  /// The photos of albums and folders that are excluded from All Photos
  Future<Set<String>> getLeftOut() async => {
    ...await _db.select(_db.excludedRemoteAsset).map((row) => row.assetId).get(),
  };

  Future<List<RemoteAsset>> getStackChildren(RemoteAsset asset) {
    final stackId = asset.stackId;
    if (stackId == null) {
      return Future.value(const []);
    }

    final query = _db.remoteAssetEntity.select()
      ..where(
        (row) =>
            row.stackId.equals(stackId) &
            row.id.equals(asset.id).not() &
            row.deletedAt.isNull() &
            row.visibility.equalsValue(AssetVisibility.timeline),
      )
      ..orderBy([(row) => OrderingTerm.asc(row.createdAt)]);

    return query.map((row) => row.toDto()).get();
  }

  Stream<ExifInfo?> watchExif(String id) => _db.managers.remoteExifEntity
      .filter((row) => row.assetId.id.equals(id))
      .map((row) => row.toDto())
      .watchSingleOrNull();

  /// The towns with photos, each with its latest one (as [photosByName] knows it)
  Future<List<(String, String)>> getPlaces(String userId) async {
    final rows = await _db
        .customSelect(
          '''
            SELECT city, photo, MAX(created_at) FROM (
              SELECT exif.city, asset.id AS photo, asset.created_at
              FROM remote_exif_entity exif
              INNER JOIN remote_asset_entity asset ON asset.id = exif.asset_id
              WHERE exif.city IS NOT NULL AND asset.owner_id = ?1 AND asset.deleted_at IS NULL AND asset.visibility = 0
              UNION ALL
              SELECT detail.city, only.face_asset_id, file.created_at
              FROM phone_detail_entity detail
              INNER JOIN local_asset_entity file ON file.checksum = detail.checksum
              INNER JOIN phone_only_asset only ON only.asset_id = file.id
              WHERE detail.city IS NOT NULL
            )
            GROUP BY city
            ORDER BY city
          ''',
          variables: [Variable.withString(userId)],
        )
        .get();
    return [for (final row in rows) (row.read('city'), row.read('photo'))];
  }

  Future<void> trash(List<String> ids) {
    return _db.batch((batch) async {
      for (final id in ids) {
        batch.update(
          _db.remoteAssetEntity,
          RemoteAssetEntityCompanion(deletedAt: Value(DateTime.now())),
          where: (e) => e.id.equals(id),
        );
      }
    });
  }

  Future<void> restoreTrash(List<String> ids) {
    return _db.batch((batch) async {
      for (final id in ids) {
        batch.update(
          _db.remoteAssetEntity,
          const RemoteAssetEntityCompanion(deletedAt: Value(null)),
          where: (e) => e.id.equals(id),
        );
      }
    });
  }

  Future<void> deleteAssets(List<String> ids) {
    return _db.batch((batch) {
      for (final id in ids) {
        batch.deleteWhere(_db.remoteAssetEntity, (row) => row.id.equals(id));
      }
    });
  }

  Future<void> stack(String userId, StackResponse stack) {
    return _db.transaction(() async {
      final stackIds = await _db.managers.stackEntity
          .filter((row) => row.primaryAssetId.isIn(stack.assetIds))
          .map((row) => row.id)
          .get();

      await _db.batch((batch) {
        for (final stackId in stackIds) {
          batch.deleteWhere(_db.stackEntity, (row) => row.id.equals(stackId));
        }
      });

      await _db.batch((batch) {
        final companion = StackEntityCompanion(ownerId: Value(userId), primaryAssetId: Value(stack.primaryAssetId));

        batch.insert(_db.stackEntity, companion.copyWith(id: Value(stack.id)), onConflict: DoUpdate((_) => companion));

        for (final assetId in stack.assetIds) {
          batch.update(
            _db.remoteAssetEntity,
            RemoteAssetEntityCompanion(stackId: Value(stack.id)),
            where: (e) => e.id.equals(assetId),
          );
        }
      });
    });
  }

  Future<void> unStack(List<String> stackIds) {
    return _db.transaction(() async {
      await _db.batch((batch) {
        for (final stackId in stackIds) {
          batch.deleteWhere(_db.stackEntity, (row) => row.id.equals(stackId));
        }
      });

      // TODO: delete this after adding foreign key on stackId
      await _db.batch((batch) {
        for (final stackId in stackIds) {
          batch.update(
            _db.remoteAssetEntity,
            const RemoteAssetEntityCompanion(stackId: Value(null)),
            where: (e) => e.stackId.equals(stackId),
          );
        }
      });
    });
  }

  Future<void> updateDescription(String assetId, String description) async {
    await (_db.remoteExifEntity.update()..where((row) => row.assetId.equals(assetId))).write(
      RemoteExifEntityCompanion(description: Value(description)),
    );
  }

  /// Of all originals together, in bytes
  Future<int> getTotalSize(Iterable<String> ids) async {
    final size = _db.remoteExifEntity.fileSize.sum();
    var total = 0;
    for (final part in ids.slices(kDriftMaxChunk)) {
      final query = _db.remoteExifEntity.selectOnly()
        ..addColumns([size])
        ..where(_db.remoteExifEntity.assetId.isIn(part));
      total += (await query.getSingle()).read(size) ?? 0;
    }
    return total;
  }

  /// The caption that waits for one of these [ids], of a photo in Drime or on this phone. null: there is none.
  Stream<String?> watchWaitingCaption(Iterable<String> ids) =>
      (_db.waitingCaptionEntity.select()
            ..where((row) => row.assetId.isIn(ids))
            ..limit(1))
          .map((row) => row.caption)
          .watchSingleOrNull();

  Future<void> keepCaption(String assetId, String caption, {String? checksum}) => _db.waitingCaptionEntity.insertOne(
    WaitingCaptionEntityCompanion.insert(assetId: assetId, caption: caption, checksum: Value(checksum)),
    mode: InsertMode.insertOrReplace,
  );

  /// Not one that somebody has changed since ([caption] is what was saved).
  Future<void> forgetCaption(Iterable<String> ids, {String? caption}) => _db.waitingCaptionEntity.deleteWhere(
    (row) => row.assetId.isIn(ids) & (caption == null ? const Constant(true) : row.caption.equals(caption)),
  );

  /// Captions whose photo is in Drime by now
  Future<List<({String assetId, String remoteId, String caption})>> getDueCaptions(String userId) async {
    final rows = await _db
        .customSelect(
          '''
            SELECT w.asset_id, w.caption, r.id
            FROM waiting_caption_entity w
            LEFT JOIN local_asset_entity l ON l.id = w.asset_id
            INNER JOIN remote_asset_entity r ON r.id = w.asset_id OR r.checksum = COALESCE(l.checksum, w.checksum)
            WHERE r.owner_id = ?1 AND r.deleted_at IS NULL
            GROUP BY w.asset_id
          ''',
          variables: [Variable.withString(userId)],
        )
        .get();
    return [
      for (final row in rows) (assetId: row.read('asset_id'), remoteId: row.read('id'), caption: row.read('caption')),
    ];
  }

  /// A new date or place for a photo that is not in Drime yet: shown on this phone from now on, sent later
  Future<void> keepChange(LocalAsset asset, {DateTime? createdAt, String? dateTime, LatLng? location}) async {
    final (waiting, local) = (_db.waitingChangeEntity, _db.localAssetEntity);
    final change = WaitingChangeEntityCompanion(
      assetId: Value(asset.id),
      checksum: Value(asset.checksum),
      createdAt: .absentIfNull(createdAt),
      groupDate: .absentIfNull(createdAt == null ? null : timelineGroupDate(createdAt.toLocal())),
      newDate: .absentIfNull(dateTime),
      latitude: .absentIfNull(location?.latitude),
      longitude: .absentIfNull(location?.longitude),
    );
    await _db.batch((batch) {
      batch.insert(waiting, change, onConflict: DoUpdate((_) => change));
      if (createdAt != null) {
        batch.update(
          local,
          LocalAssetEntityCompanion(createdAt: Value(createdAt), groupDate: change.groupDate),
          where: (row) => row.id.equals(asset.id),
        );
      }
      if (location != null) {
        // read anew, with this place
        batch.deleteWhere(_db.phoneDetailEntity, (row) => row.checksum.equalsNullable(asset.checksum));
      }
    });
  }

  Stream<LatLng?> watchWaitingPlace(String? localId) => localId == null
      ? Stream.value(null)
      : (_db.waitingChangeEntity.select()..where((row) => row.assetId.equals(localId))).watchSingleOrNull().map(
          (row) => row?.latitude == null || row?.longitude == null ? null : LatLng(row!.latitude!, row.longitude!),
        );

  /// Dates and places whose photo is in Drime by now
  Future<List<({String assetId, String remoteId, String? dateTime, LatLng? location})>> getDueChanges(
    String userId,
  ) async {
    final rows = await _db
        .customSelect(
          '''
            SELECT w.asset_id, w.new_date, w.latitude, w.longitude, r.id
            FROM waiting_change_entity w
            LEFT JOIN local_asset_entity l ON l.id = w.asset_id
            INNER JOIN remote_asset_entity r ON r.checksum = COALESCE(l.checksum, w.checksum)
            WHERE r.owner_id = ?1 AND r.deleted_at IS NULL
            GROUP BY w.asset_id
          ''',
          variables: [Variable.withString(userId)],
        )
        .get();
    return [
      for (final row in rows)
        (
          assetId: row.read('asset_id'),
          remoteId: row.read('id'),
          dateTime: row.readNullable('new_date'),
          location: switch ((row.readNullable<double>('latitude'), row.readNullable<double>('longitude'))) {
            (final latitude?, final longitude?) => LatLng(latitude, longitude),
            _ => null,
          },
        ),
    ];
  }

  Future<void> forgetChange(String assetId) =>
      _db.waitingChangeEntity.deleteWhere((row) => row.assetId.equals(assetId));

  Future<void> updateRating(String assetId, int? rating) async {
    await (_db.remoteExifEntity.update()..where((row) => row.assetId.equals(assetId))).write(
      RemoteExifEntityCompanion(rating: Value(rating)),
    );
  }

  Future<int> getCount() {
    return _db.managers.remoteAssetEntity.count();
  }

  Future<List<AssetEdit>> getAssetEdits(String assetId) {
    final query = _db.assetEditEntity.select()
      ..where((row) => row.assetId.equals(assetId) & row.action.equals(AssetEditAction.other.index).not())
      ..orderBy([(row) => OrderingTerm.asc(row.sequence)]);
    return query.map((row) => row.toDto()!).get();
  }

  Future<void> updateAssets(
    List<String> remoteIds, {
    Option<bool> isFavorite = const .none(),
    Option<AssetVisibility> visibility = const .none(),
    Option<DateTime> createdAt = const .none(),
  }) async {
    if ([isFavorite, visibility, createdAt].every((option) => option.isNone)) {
      return;
    }

    final companion = RemoteAssetEntityCompanion(
      visibility: visibility.toDriftValue(),
      isFavorite: isFavorite.toDriftValue(),
      createdAt: createdAt.toDriftValue(),
    );
    final columns = companion.toColumns(true);
    if (createdAt case Some(:final value)) {
      columns['group_date'] = coalesce([
        _db.remoteAssetEntity.localDateTime.strftime('%Y-%m-%d'),
        Variable(value).modify(const DateTimeModifier.localTime()).date,
      ]);
    }
    final row = RawValuesInsertable<RemoteAssetEntityData>(columns);
    return _db.batch((batch) {
      for (final remoteId in remoteIds) {
        batch.update(_db.remoteAssetEntity, row, where: (e) => e.id.equals(remoteId));
      }
    });
  }

  Future<void> moveDates(List<String> remoteIds, Duration distance) async {
    final remote = _db.remoteAssetEntity;
    for (final slice in remoteIds.toSet().slices(kDriftMaxChunk)) {
      final rows = await (remote.select()..where((row) => row.id.isIn(slice))).get();
      await _db.batch((batch) {
        for (final row in rows) {
          final createdAt = row.createdAt.add(distance);
          final localDateTime = row.localDateTime?.add(distance);
          batch.update(
            remote,
            RemoteAssetEntityCompanion(
              createdAt: Value(createdAt),
              localDateTime: Value(localDateTime),
              groupDate: Value(timelineGroupDate(localDateTime ?? createdAt.toLocal())),
            ),
            where: (e) => e.id.equals(row.id),
          );
        }
      });
    }
  }
}
