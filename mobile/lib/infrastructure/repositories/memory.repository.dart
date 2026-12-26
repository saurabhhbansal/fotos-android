import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/query/timeline_exclusion_filter.dart';
import 'package:immich_mobile/data/db/main/table/memory/memory.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/infrastructure/repositories/memory.repository.drift.dart';
import 'package:stream_transform/stream_transform.dart';

@DriftAccessor()
class MemoryRepository extends DatabaseAccessor<Drift> with $MemoryRepositoryMixin {
  MemoryRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  Future<List<Memory>> getAll(
    String ownerId, {
    bool onlyToday = true,
    bool onlyFavorites = false,
    bool birthdaysFirst = false,
  }) async {
    final query =
        _db.select(_db.memoryEntity).join([
            innerJoin(_db.memoryAssetEntity, _db.memoryAssetEntity.memoryId.equalsExp(_db.memoryEntity.id)),
            innerJoin(
              _db.remoteAssetEntity,
              _db.remoteAssetEntity.id.equalsExp(_db.memoryAssetEntity.assetId) &
                  _db.remoteAssetEntity.deletedAt.isNull() &
                  _db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.timeline) &
                  _db.isRemoteAssetInTimeline(_db.remoteAssetEntity),
            ),
          ])
          ..where(_db.memoryEntity.ownerId.equals(ownerId))
          ..where(_db.memoryEntity.deletedAt.isNull());

    if (onlyFavorites) {
      query.where(_db.memoryEntity.isSaved.equals(true));
    }

    if (onlyToday) {
      final now = DateTime.now();
      final localUtc = DateTime.utc(now.year, now.month, now.day, 0, 0, 0);

      query.where(_db.memoryEntity.showAt.isNull() | _db.memoryEntity.showAt.isSmallerOrEqualValue(localUtc));
      query.where(_db.memoryEntity.hideAt.isNull() | _db.memoryEntity.hideAt.isBiggerOrEqualValue(localUtc));
    }

    query.orderBy([
      if (birthdaysFirst) OrderingTerm.desc(_db.memoryEntity.type.equalsValue(MemoryTypeEnum.birthday)),
      OrderingTerm.asc(_db.memoryEntity.showAt.isNull()),
      OrderingTerm.desc(_db.memoryEntity.showAt),
      OrderingTerm.desc(_db.memoryEntity.memoryAt),
      OrderingTerm.asc(_db.remoteAssetEntity.createdAt),
    ]);

    final rows = await query.get();
    if (rows.isEmpty) {
      return const [];
    }

    final memories = <String, ({MemoryEntityData memory, List<RemoteAsset> assets})>{};

    for (final row in rows) {
      final memory = row.readTable(_db.memoryEntity);
      final asset = row.readTable(_db.remoteAssetEntity);

      final entry = memories.putIfAbsent(memory.id, () => (memory: memory, assets: []));
      entry.assets.add(asset.toDto());
    }

    return memories.values.map((e) => e.memory.toDto().copyWith(assets: e.assets)).toList(growable: false);
  }

  Future<Memory?> get(String memoryId) async {
    final query =
        _db.select(_db.memoryEntity).join([
            leftOuterJoin(_db.memoryAssetEntity, _db.memoryAssetEntity.memoryId.equalsExp(_db.memoryEntity.id)),
            leftOuterJoin(
              _db.remoteAssetEntity,
              _db.remoteAssetEntity.id.equalsExp(_db.memoryAssetEntity.assetId) &
                  _db.remoteAssetEntity.deletedAt.isNull() &
                  _db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.timeline) &
                  _db.isRemoteAssetInTimeline(_db.remoteAssetEntity),
            ),
          ])
          ..where(_db.memoryEntity.id.equals(memoryId))
          ..where(_db.memoryEntity.deletedAt.isNull())
          ..orderBy([OrderingTerm.desc(_db.memoryEntity.memoryAt), OrderingTerm.asc(_db.remoteAssetEntity.createdAt)]);

    final rows = await query.get();

    if (rows.isEmpty) {
      return null;
    }

    final memory = rows.first.readTable(_db.memoryEntity);
    final assets = <RemoteAsset>[];

    for (final row in rows) {
      final asset = row.readTableOrNull(_db.remoteAssetEntity);
      if (asset != null) {
        assets.add(asset.toDto());
      }
    }

    // Every asset is gone or kept out of the timeline
    if (assets.isEmpty) {
      return null;
    }

    return memory.toDto().copyWith(assets: assets);
  }

  Future<int> getCount() {
    return _db.managers.memoryEntity.count();
  }

  Stream<void> watchChanges() {
    final excluded = _db.excludedRemoteAsset;
    final excludedChanges = _db
        .select(excluded)
        .map((row) => row.assetId)
        .watch()
        .map((ids) => ids.toSet())
        .distinct(const SetEquality<String>().equals)
        .skip(1);
    return _db
        .tableUpdates(TableUpdateQuery.onAllTables([_db.memoryEntity, _db.memoryAssetEntity]))
        .map<void>((_) {})
        .merge(excludedChanges.map<void>((_) {}));
  }
}

extension on MemoryEntityData {
  Memory toDto() {
    return Memory(
      id: id,
      createdAt: createdAt,
      updatedAt: updatedAt,
      deletedAt: deletedAt,
      ownerId: ownerId,
      type: type,
      data: MemoryData.fromJson(data),
      isSaved: isSaved,
      memoryAt: memoryAt,
      seenAt: seenAt,
      showAt: showAt,
      hideAt: hideAt,
      assets: [],
    );
  }
}
