import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/album_wish.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/remote/album.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/album_asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/album_user.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.drift.dart';
import 'package:immich_mobile/utils/datetime_helpers.dart';

enum SortRemoteAlbumsBy { id, updatedAt }

@DriftAccessor()
class RemoteAlbumRepository extends DatabaseAccessor<Drift> with $RemoteAlbumRepositoryMixin {
  RemoteAlbumRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  Future<List<RemoteAlbum>> getAll({Set<SortRemoteAlbumsBy> sortBy = const {SortRemoteAlbumsBy.updatedAt}}) {
    // Count non-trashed assets via the joined asset table. Filtering trashed assets in the
    // join condition (instead of the where clause) keeps albums whose assets are all trashed
    // in the result, the same way truly empty albums are kept
    final assetCount = _db.remoteAssetEntity.id.count(distinct: true);

    final query = _db.remoteAlbumEntity.select().join([
      leftOuterJoin(
        _db.remoteAlbumAssetEntity,
        _db.remoteAlbumAssetEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
        useColumns: false,
      ),
      leftOuterJoin(
        _db.remoteAssetEntity,
        _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId) &
            _db.remoteAssetEntity.deletedAt.isNull(),
        useColumns: false,
      ),
      leftOuterJoin(
        _db.remoteAlbumUserEntity,
        _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
        useColumns: false,
      ),
      innerJoin(
        _db.userEntity,
        _db.userEntity.id.equalsExp(_db.remoteAlbumUserEntity.userId) &
            _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id) &
            _db.remoteAlbumUserEntity.role.equalsValue(AlbumUserRole.owner),
        useColumns: false,
      ),
    ]);
    query
      ..addColumns([assetCount])
      ..addColumns([_db.userEntity.name, _db.userEntity.id])
      ..addColumns([_db.remoteAlbumUserEntity.userId.count(distinct: true)])
      ..groupBy([_db.remoteAlbumEntity.id]);

    if (sortBy.isNotEmpty) {
      final orderings = <OrderingTerm>[];
      for (final sort in sortBy) {
        orderings.add(switch (sort) {
          SortRemoteAlbumsBy.id => OrderingTerm.asc(_db.remoteAlbumEntity.id),
          SortRemoteAlbumsBy.updatedAt => OrderingTerm.desc(_db.remoteAlbumEntity.updatedAt),
        });
      }
      query.orderBy(orderings);
    }

    return query
        .map(
          (row) => row
              .readTable(_db.remoteAlbumEntity)
              .toDto(
                assetCount: row.read(assetCount) ?? 0,
                ownerId: row.read(_db.userEntity.id)!,
                ownerName: row.read(_db.userEntity.name)!,
                isShared: row.read(_db.remoteAlbumUserEntity.userId.count(distinct: true))! > 0,
              ),
        )
        .get();
  }

  Future<RemoteAlbum?> get(String albumId) {
    final assetCount = _db.remoteAssetEntity.id.count(distinct: true);

    final query =
        _db.remoteAlbumEntity.select().join([
            leftOuterJoin(
              _db.remoteAlbumAssetEntity,
              _db.remoteAlbumAssetEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
              useColumns: false,
            ),
            leftOuterJoin(
              _db.remoteAssetEntity,
              _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId) &
                  _db.remoteAssetEntity.deletedAt.isNull(),
              useColumns: false,
            ),
            leftOuterJoin(
              _db.remoteAlbumUserEntity,
              _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
              useColumns: false,
            ),
            innerJoin(
              _db.userEntity,
              _db.userEntity.id.equalsExp(_db.remoteAlbumUserEntity.userId) &
                  _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id) &
                  _db.remoteAlbumUserEntity.role.equalsValue(AlbumUserRole.owner),
              useColumns: false,
            ),
          ])
          ..where(_db.remoteAlbumEntity.id.equals(albumId))
          ..addColumns([assetCount])
          ..addColumns([_db.userEntity.name, _db.userEntity.id])
          ..addColumns([_db.remoteAlbumUserEntity.userId.count(distinct: true)])
          ..groupBy([_db.remoteAlbumEntity.id]);

    return query
        .map(
          (row) => row
              .readTable(_db.remoteAlbumEntity)
              .toDto(
                assetCount: row.read(assetCount) ?? 0,
                ownerId: row.read(_db.userEntity.id)!,
                ownerName: row.read(_db.userEntity.name)!,
                isShared: row.read(_db.remoteAlbumUserEntity.userId.count(distinct: true))! > 0,
              ),
        )
        .getSingleOrNull();
  }

  Future<List<RemoteAlbum>> getAllByName(String albumName, String ownerId) {
    final query = _db.remoteAlbumEntity.select().join([
      innerJoin(
        _db.remoteAlbumUserEntity,
        _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id) &
            _db.remoteAlbumUserEntity.userId.equals(ownerId) &
            _db.remoteAlbumUserEntity.role.equalsValue(AlbumUserRole.owner),
        useColumns: false,
      ),
    ]);

    query
      ..addColumns([_db.remoteAlbumUserEntity.userId])
      ..where(_db.remoteAlbumEntity.name.equals(albumName))
      ..orderBy([OrderingTerm.desc(_db.remoteAlbumEntity.createdAt)]);

    return query
        .map(
          (row) => row
              .readTable(_db.remoteAlbumEntity)
              .toDto(ownerId: row.read(_db.remoteAlbumUserEntity.userId)!, ownerName: '', isShared: false),
        )
        .get();
  }

  Future<void> create(RemoteAlbum album, List<String> assetIds) async {
    await _db.transaction(() async {
      final entity = RemoteAlbumEntityCompanion(
        id: Value(album.id),
        name: Value(album.name),
        createdAt: Value(album.createdAt),
        updatedAt: Value(album.updatedAt),
        description: Value(album.description),
        thumbnailAssetId: Value(album.thumbnailAssetId ?? (assetIds.isNotEmpty ? assetIds.first : null)),
        isActivityEnabled: Value(album.isActivityEnabled),
        order: Value(album.order),
      );

      await _db.remoteAlbumEntity.insertOne(entity);

      await _db.remoteAlbumUserEntity.insertOne(
        RemoteAlbumUserEntityCompanion(
          albumId: Value(album.id),
          userId: Value(album.ownerId),
          role: const Value(AlbumUserRole.owner),
        ),
      );

      if (assetIds.isNotEmpty) {
        final albumAssets = assetIds.map(
          (assetId) => RemoteAlbumAssetEntityCompanion(albumId: Value(album.id), assetId: Value(assetId)),
        );

        await _db.batch((batch) {
          batch.insertAll(_db.remoteAlbumAssetEntity, albumAssets);
        });
      }
    });
  }

  Future<void> updateAlbum(RemoteAlbum album) async {
    // Not a replace, which would reset what is not in the companion
    await (_db.remoteAlbumEntity.update()..where((row) => row.id.equals(album.id))).write(
      RemoteAlbumEntityCompanion(
        name: Value(album.name),
        createdAt: Value(album.createdAt),
        updatedAt: Value(album.updatedAt),
        description: Value(album.description),
        thumbnailAssetId: Value(album.thumbnailAssetId),
        isActivityEnabled: Value(album.isActivityEnabled),
        isPinned: Value(album.isPinned),
        order: Value(album.order),
      ),
    );
  }

  Future<void> setExcludedFromTimeline(String albumId, bool isExcluded) async {
    final query = _db.remoteAlbumEntity.update()..where((row) => row.id.equals(albumId));
    await query.write(RemoteAlbumEntityCompanion(isExcludedFromTimeline: Value(isExcluded)));
  }

  Future<void> removeAssets(String albumId, List<String> assetIds) {
    return _db.batch((batch) {
      for (final assetId in assetIds) {
        batch.deleteWhere(
          _db.remoteAlbumAssetEntity,
          (row) => row.albumId.equals(albumId) & row.assetId.equals(assetId),
        );
      }
    });
  }

  Stream<(DateTime, DateTime)> watchDateRange(String albumId) {
    final query = _db.remoteAlbumAssetEntity.selectOnly()
      ..where(_db.remoteAlbumAssetEntity.albumId.equals(albumId))
      ..addColumns([_db.remoteAssetEntity.createdAt.min(), _db.remoteAssetEntity.createdAt.max()])
      ..join([
        innerJoin(_db.remoteAssetEntity, _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId)),
      ]);

    return query.map((row) {
      final minDate = row.read(_db.remoteAssetEntity.createdAt.min());
      final maxDate = row.read(_db.remoteAssetEntity.createdAt.max());
      return (minDate ?? DateTime.now(), maxDate ?? DateTime.now());
    }).watchSingle();
  }

  Future<List<UserDto>> getSharedUsers(String albumId) async {
    final albumUserRows = await (_db.select(
      _db.remoteAlbumUserEntity,
    )..where((row) => row.albumId.equals(albumId) & row.role.isNotValue(AlbumUserRole.owner.index))).get();

    if (albumUserRows.isEmpty) {
      return [];
    }

    final userIds = albumUserRows.map((row) => row.userId);

    return (_db.select(_db.userEntity)..where((row) => row.id.isIn(userIds)))
        .map(
          (user) => UserDto(
            id: user.id,
            email: user.email,
            name: user.name,
            memoryEnabled: true,
            inTimeline: false,
            isPartnerSharedBy: false,
            isPartnerSharedWith: false,
            profileChangedAt: user.profileChangedAt,
            hasProfileImage: user.hasProfileImage,
            avatarColor: user.avatarColor,
          ),
        )
        .get();
  }

  Future<AlbumUserRole?> getUserRole(String albumId, String userId) async {
    final query = _db.remoteAlbumUserEntity.select()
      ..where((row) => row.albumId.equals(albumId) & row.userId.equals(userId))
      ..limit(1);

    final result = await query.getSingleOrNull();
    return result?.role;
  }

  Future<List<RemoteAsset>> getAssets(String albumId) {
    final query = _db.remoteAlbumAssetEntity.select().join([
      innerJoin(_db.remoteAssetEntity, _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId)),
    ])..where(_db.remoteAlbumAssetEntity.albumId.equals(albumId));

    return query.map((row) => row.readTable(_db.remoteAssetEntity).toDto()).get();
  }

  Future<int> addAssets(String albumId, List<String> assetIds) async {
    if (assetIds.isEmpty) {
      return 0;
    }

    final albumAssets = assetIds.map(
      (assetId) => RemoteAlbumAssetEntityCompanion(albumId: Value(albumId), assetId: Value(assetId)),
    );

    await _db.transaction(() async {
      await _db.batch((batch) {
        batch.insertAll(_db.remoteAlbumAssetEntity, albumAssets);
      });

      final album = _db.update(_db.remoteAlbumEntity)
        ..where((row) => row.id.equals(albumId) & row.thumbnailAssetId.isNull());

      await album.write(RemoteAlbumEntityCompanion(thumbnailAssetId: Value(assetIds.first)));
    });

    return assetIds.length;
  }

  /// Inserts a placeholder `remote_asset_entity` row from a freshly-uploaded
  /// local asset. Skips silently if a row with the same id or
  /// (owner_id, checksum) already exists — sync will overwrite with the
  /// authoritative server data once the AssetUploadReadyV1 event is processed.
  Future<void> upsertRemoteAssetStub({
    required String remoteId,
    required String ownerId,
    required LocalAsset source,
  }) async {
    await _db
        .into(_db.remoteAssetEntity)
        .insert(
          RemoteAssetEntityCompanion(
            id: Value(remoteId),
            ownerId: Value(ownerId),
            checksum: Value(source.checksum ?? remoteId),
            name: Value(source.name),
            type: Value(source.type),
            createdAt: Value(source.createdAt),
            updatedAt: Value(source.updatedAt),
            width: Value(source.width),
            height: Value(source.height),
            durationMs: Value(source.durationMs),
            isFavorite: Value(source.isFavorite),
            visibility: const Value(AssetVisibility.timeline),
            isEdited: Value(source.isEdited),
            groupDate: Value(timelineGroupDate(source.createdAt.toLocal())),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  Future<void> addUsers(String albumId, List<String> userIds) {
    final albumUsers = userIds.map(
      (assetId) => RemoteAlbumUserEntityCompanion(
        albumId: Value(albumId),
        userId: Value(assetId),
        role: const Value(AlbumUserRole.editor),
      ),
    );

    return _db.batch((batch) {
      batch.insertAll(_db.remoteAlbumUserEntity, albumUsers);
    });
  }

  Future<void> removeUser(String albumId, {required String userId}) {
    return _db.remoteAlbumUserEntity.deleteWhere((row) => row.albumId.equals(albumId) & row.userId.equals(userId));
  }

  Future<void> deleteAlbum(String albumId) async {
    return _db.transaction(() async {
      await _db.remoteAlbumEntity.deleteWhere((table) => table.id.equals(albumId));
    });
  }

  Future<void> setActivityStatus(String albumId, bool isEnabled) async {
    final query = _db.update(_db.remoteAlbumEntity)..where((row) => row.id.equals(albumId));

    await query.write(RemoteAlbumEntityCompanion(isActivityEnabled: Value(isEnabled)));
  }

  Stream<RemoteAlbum?> watchAlbum(String albumId) {
    final query =
        _db.remoteAlbumEntity.select().join([
            leftOuterJoin(
              _db.remoteAlbumAssetEntity,
              _db.remoteAlbumAssetEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
              useColumns: false,
            ),
            leftOuterJoin(
              _db.remoteAssetEntity,
              _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId),
              useColumns: false,
            ),
            leftOuterJoin(
              _db.remoteAlbumUserEntity,
              _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
              useColumns: false,
            ),
            innerJoin(
              _db.userEntity,
              _db.userEntity.id.equalsExp(_db.remoteAlbumUserEntity.userId) &
                  _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id) &
                  _db.remoteAlbumUserEntity.role.equalsValue(AlbumUserRole.owner),
              useColumns: false,
            ),
          ])
          ..where(_db.remoteAlbumEntity.id.equals(albumId))
          ..addColumns([_db.userEntity.name, _db.userEntity.id])
          ..addColumns([_db.remoteAlbumUserEntity.userId.count(distinct: true)])
          ..groupBy([_db.remoteAlbumEntity.id]);

    return query.map((row) {
      final album = row
          .readTable(_db.remoteAlbumEntity)
          .toDto(
            ownerId: row.read(_db.userEntity.id)!,
            ownerName: row.read(_db.userEntity.name)!,
            isShared: row.read(_db.remoteAlbumUserEntity.userId.count(distinct: true))! > 0,
          );

      return album;
    }).watchSingleOrNull();
  }

  Future<List<String>> getSortedAlbumIds(List<String> albumIds, {required AssetDateAggregation aggregation}) async {
    if (albumIds.isEmpty) {
      return [];
    }

    final jsonIds = jsonEncode(albumIds);
    final sqlAgg = aggregation == AssetDateAggregation.start ? 'MIN' : 'MAX';

    final rows = await _db
        .customSelect(
          '''
          SELECT
            raae.album_id,
            $sqlAgg(rae.local_date_time) AS asset_date
          FROM json_each(?) ids
          INNER JOIN remote_album_asset_entity raae
            ON raae.album_id = ids.value
          INNER JOIN remote_asset_entity rae
            ON rae.id = raae.asset_id
          GROUP BY raae.album_id
          ORDER BY asset_date ASC
          ''',
          variables: [Variable<String>(jsonIds)],
          readsFrom: {_db.remoteAlbumAssetEntity, _db.remoteAssetEntity},
        )
        .get();

    return rows.map((row) => row.read<String>('album_id')).toList();
  }

  Future<int> getCount() {
    return _db.managers.remoteAlbumEntity.count();
  }

  Future<UserDto> getOwner(String albumId) {
    final query =
        _db.userEntity.select().join([
          innerJoin(
            _db.remoteAlbumUserEntity,
            _db.userEntity.id.equalsExp(_db.remoteAlbumUserEntity.userId),
            useColumns: false,
          ),
        ])..where(
          _db.remoteAlbumUserEntity.albumId.equals(albumId) &
              _db.remoteAlbumUserEntity.role.equalsValue(AlbumUserRole.owner),
        );

    return query
        .map(
          (row) => UserDto(
            id: row.read(_db.userEntity.id)!,
            email: row.read(_db.userEntity.email)!,
            name: row.read(_db.userEntity.name)!,
            memoryEnabled: true,
            inTimeline: false,
            isPartnerSharedBy: false,
            isPartnerSharedWith: false,
            profileChangedAt: row.read(_db.userEntity.profileChangedAt)!,
            hasProfileImage: row.read(_db.userEntity.hasProfileImage)!,
            avatarColor: AvatarColor.values[row.read(_db.userEntity.avatarColor)!],
          ),
        )
        .getSingle();
  }

  /// Photos of this phone that join the album once Drime has them
  Future<void> addWishes(String albumId, Iterable<LocalAsset> assets) => _db.albumWishEntity.insertAll([
    for (final asset in assets)
      AlbumWishEntityCompanion.insert(albumId: albumId, assetId: asset.id, checksum: Value(asset.checksum)),
  ], mode: InsertMode.insertOrReplace);

  Future<void> removeWishes(String albumId, {Iterable<String>? assetIds}) => _db.albumWishEntity.deleteWhere(
    (row) => row.albumId.equals(albumId) & (assetIds == null ? const Constant(true) : row.assetId.isIn(assetIds)),
  );

  /// Photos that wait to join an album, or captions, dates and places for their photo. (One for a photo that is neither on the phone nor in
  /// Drime any more counts for nothing.)
  Future<bool> hasWishes() async {
    final found = await _db
        .customSelect(
          'SELECT 1 FROM (SELECT asset_id, checksum FROM album_wish_entity '
          'UNION ALL SELECT asset_id, checksum FROM waiting_caption_entity '
          'UNION ALL SELECT asset_id, checksum FROM waiting_change_entity) w '
          'WHERE EXISTS (SELECT 1 FROM local_asset_entity l WHERE l.id = w.asset_id) '
          'OR EXISTS (SELECT 1 FROM remote_asset_entity r WHERE r.checksum = w.checksum OR r.id = w.asset_id) LIMIT 1',
        )
        .get();
    return found.isNotEmpty;
  }

  Stream<List<LocalAsset>> watchWishes(String albumId) {
    final query = _db.albumWishEntity.select().join([
      innerJoin(_db.localAssetEntity, _db.localAssetEntity.id.equalsExp(_db.albumWishEntity.assetId)),
    ])..where(_db.albumWishEntity.albumId.equals(albumId));
    return query.map((row) => row.readTable(_db.localAssetEntity).toDto()).watch();
  }

  /// Those that Drime has by now: album → file of this phone → item in Drime. What is hidden waits until it is shown.
  Future<Map<String, Map<String, String>>> getFulfilledWishes(String userId) async {
    final (wish, local, remote) = (_db.albumWishEntity, _db.localAssetEntity, _db.remoteAssetEntity);
    final query =
        wish.select().join([
            leftOuterJoin(local, local.id.equalsExp(wish.assetId), useColumns: false),
            innerJoin(remote, remote.checksum.equalsExp(coalesce([local.checksum, wish.checksum])), useColumns: false),
            innerJoin(_db.remoteAlbumEntity, _db.remoteAlbumEntity.id.equalsExp(wish.albumId), useColumns: false),
          ])
          ..addColumns([remote.id])
          ..where(
            remote.ownerId.equals(userId) &
                remote.deletedAt.isNull() &
                remote.visibility.equalsValue(AssetVisibility.timeline),
          );
    final found = <String, Map<String, String>>{};
    for (final row in await query.get()) {
      final data = row.readTable(wish);
      (found[data.albumId] ??= {})[data.assetId] = row.read(remote.id)!;
    }
    return found;
  }

  /// Remembers which photos of a phone folder are in its album now.
  Future<void> rememberLinked(String localAlbumId, String remoteAlbumId) => _db.customInsert(
    '''
      INSERT OR IGNORE INTO linked_asset_entity (album_id, checksum)
      SELECT laa.album_id, lae.checksum
      FROM local_album_asset_entity laa
      INNER JOIN local_asset_entity lae ON lae.id = laa.asset_id
      INNER JOIN remote_asset_entity rae ON rae.checksum = lae.checksum
      INNER JOIN remote_album_asset_entity raa ON raa.asset_id = rae.id AND raa.album_id = ?2
      WHERE laa.album_id = ?1 AND lae.checksum IS NOT NULL
    ''',
    variables: [Variable.withString(localAlbumId), Variable.withString(remoteAlbumId)],
    updates: {_db.linkedAssetEntity},
  );

  /// Whether the folder ever had an album
  Future<bool> wasLinked(String localAlbumId) async =>
      await (_db.linkedAssetEntity.select()
            ..where((row) => row.albumId.equals(localAlbumId))
            ..limit(1))
          .getSingleOrNull() !=
      null;

  Future<void> forgetLinked(String localAlbumId) =>
      _db.linkedAssetEntity.deleteWhere((row) => row.albumId.equals(localAlbumId));

  Future<List<String>> getLinkedAssetIds(String userId, String localAlbumId, String remoteAlbumId) async {
    // Find remote asset ids that:
    // 1. Belong to the provided local album (via local_album_asset_entity)
    // 2. Have been uploaded (i.e. a matching remote asset exists for the same checksum & owner)
    // 3. Are NOT already in the remote album (remote_album_asset_entity), and never were
    final query = _db.remoteAssetEntity.selectOnly()
      ..addColumns([_db.remoteAssetEntity.id])
      ..join([
        innerJoin(
          _db.localAssetEntity,
          _db.remoteAssetEntity.checksum.equalsExp(_db.localAssetEntity.checksum),
          useColumns: false,
        ),
        innerJoin(
          _db.localAlbumAssetEntity,
          _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id),
          useColumns: false,
        ),
        // Left join remote album assets to exclude those already in the remote album
        leftOuterJoin(
          _db.remoteAlbumAssetEntity,
          _db.remoteAlbumAssetEntity.assetId.equalsExp(_db.remoteAssetEntity.id) &
              _db.remoteAlbumAssetEntity.albumId.equals(remoteAlbumId),
          useColumns: false,
        ),
      ])
      ..where(
        _db.remoteAssetEntity.ownerId.equals(userId) &
            _db.remoteAssetEntity.deletedAt.isNull() &
            _db.localAlbumAssetEntity.albumId.equals(localAlbumId) &
            _db.remoteAlbumAssetEntity.assetId.isNull() & // only those not yet linked
            notExistsQuery(
              _db.linkedAssetEntity.selectOnly()
                ..addColumns([_db.linkedAssetEntity.checksum])
                ..where(
                  _db.linkedAssetEntity.albumId.equals(localAlbumId) &
                      _db.linkedAssetEntity.checksum.equalsExp(_db.remoteAssetEntity.checksum),
                ),
            ),
      );

    return query.map((row) => row.read(_db.remoteAssetEntity.id)!).get();
  }

  Future<List<RemoteAlbum>> getAlbumsContainingAsset(String assetId) async {
    // Note: this needs to be 2 queries as the where clause filtering causes the assetCount to always be 1
    final albumIdsQuery = _db.remoteAlbumAssetEntity.selectOnly()
      ..addColumns([_db.remoteAlbumAssetEntity.albumId])
      ..where(_db.remoteAlbumAssetEntity.assetId.equals(assetId));

    final albumIds = await albumIdsQuery.map((row) => row.read(_db.remoteAlbumAssetEntity.albumId)!).get();

    if (albumIds.isEmpty) {
      return [];
    }

    final assetCount = _db.remoteAssetEntity.id.count(distinct: true);
    final query =
        _db.remoteAlbumEntity.select().join([
            leftOuterJoin(
              _db.remoteAlbumAssetEntity,
              _db.remoteAlbumAssetEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
              useColumns: false,
            ),
            leftOuterJoin(
              _db.remoteAssetEntity,
              _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId) &
                  _db.remoteAssetEntity.deletedAt.isNull(),
              useColumns: false,
            ),
            leftOuterJoin(
              _db.remoteAlbumUserEntity,
              _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id),
              useColumns: false,
            ),
            innerJoin(
              _db.userEntity,
              _db.userEntity.id.equalsExp(_db.remoteAlbumUserEntity.userId) &
                  _db.remoteAlbumUserEntity.albumId.equalsExp(_db.remoteAlbumEntity.id) &
                  _db.remoteAlbumUserEntity.role.equalsValue(AlbumUserRole.owner),
              useColumns: false,
            ),
          ])
          ..where(_db.remoteAlbumEntity.id.isIn(albumIds))
          ..addColumns([assetCount])
          ..addColumns([_db.remoteAlbumUserEntity.userId.count(distinct: true)])
          ..addColumns([_db.userEntity.name, _db.userEntity.id])
          ..groupBy([_db.remoteAlbumEntity.id]);

    return query
        .map(
          (row) => row
              .readTable(_db.remoteAlbumEntity)
              .toDto(
                ownerId: row.read(_db.userEntity.id)!,
                ownerName: row.read(_db.userEntity.name) ?? '',
                isShared: row.read(_db.remoteAlbumUserEntity.userId.count(distinct: true))! > 0,
                assetCount: row.read(assetCount) ?? 0,
              ),
        )
        .get();
  }
}

extension on RemoteAlbumEntityData {
  RemoteAlbum toDto({int assetCount = 0, required String ownerName, required String ownerId, required bool isShared}) {
    return RemoteAlbum(
      id: id,
      name: name,
      ownerId: ownerId,
      createdAt: createdAt,
      updatedAt: updatedAt,
      description: description,
      thumbnailAssetId: thumbnailAssetId,
      isActivityEnabled: isActivityEnabled,
      isPinned: isPinned,
      order: order,
      assetCount: assetCount,
      ownerName: ownerName,
      isShared: isShared,
      isExcludedFromTimeline: isExcludedFromTimeline,
    );
  }
}
