import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/query/merged_asset.drift.dart';
import 'package:immich_mobile/data/db/main/query/timeline_exclusion_filter.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/photo_kind.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/stack.drift.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/infrastructure/repositories/map.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/timeline.repository.drift.dart';
import 'package:intl/intl.dart';
import 'package:stream_transform/stream_transform.dart';

@DriftAccessor()
class TimelineRepository extends DatabaseAccessor<Drift> with $TimelineRepositoryMixin {
  TimelineRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  Stream<List<String>> watchTimelineUserIds(String userId) {
    final query = _db.partnerEntity.selectOnly()
      ..addColumns([_db.partnerEntity.sharedById])
      ..where(_db.partnerEntity.inTimeline.equals(true) & _db.partnerEntity.sharedWithId.equals(userId));

    return query
        .map((row) => row.read(_db.partnerEntity.sharedById)!)
        .watch()
        // Add current user ID to the list
        .map((users) => users..add(userId));
  }

  /// Without a [filter] and with [showScreenshots] these are All Photos.
  TimelineQuery main(
    List<String> userIds,
    GroupAssetsBy groupBy, {
    TimelineFilter filter = .all,
    bool showScreenshots = true,
  }) {
    final hidesScreenshots = !showScreenshots && filter != .screenshots;
    return _merged(
      userIds,
      groupBy,
      remoteFilter: (rae, stack) =>
          _db.isRemoteAssetInTimeline(rae) &
          _isTopOfStack(rae, stack) &
          (filter == .all ? const Constant(true) : _fitsRemote(rae, filter)) &
          (hidesScreenshots ? _fitsRemote(rae, .screenshots).not() : const Constant(true)),
      localFilter: (lae) =>
          _db.isLocalAssetInTimeline(lae) &
          (filter == .all ? const Constant(true) : _fitsLocal(lae, filter)) &
          (hidesScreenshots ? _fitsLocal(lae, .screenshots).not() : const Constant(true)),
    );
  }

  Expression<bool> _isTopOfStack($RemoteAssetEntityTable asset, $StackEntityTable stack) =>
      asset.stackId.isNull() | asset.id.equalsExp(stack.primaryAssetId);

  Expression<bool> _isKind(Expression<String> photo, TimelineFilter filter) {
    final kinds = _db.photoKindEntity;
    return photo.isInQuery(
      kinds.selectOnly()
        ..addColumns([kinds.photo])
        ..where(kinds.kind.equals(filter.name)),
    );
  }

  /// A new screenshot is known by its name before the kinds are worked out again.
  Expression<bool> _isNamedScreenshot(Expression<String> name, Expression<int> type) =>
      type.equals(AssetType.image.index) &
      [
        for (final start in const ['screenshot%', 'screen_shot%', 'bildschirmfoto%']) name.like(start),
      ].reduce((a, b) => a | b);

  Expression<bool> _fitsRemote($RemoteAssetEntityTable asset, TimelineFilter filter) {
    final inAlbums = _db.remoteAlbumAssetEntity;
    return switch (filter) {
      .all => const Constant(true),
      .favorites => asset.isFavorite.equals(true),
      .edited => asset.isEdited.equals(true),
      .notInAlbum => asset.id.isNotInQuery(inAlbums.selectOnly()..addColumns([inAlbums.assetId])),
      .photos => asset.type.equalsValue(AssetType.image),
      .videos => asset.type.equalsValue(AssetType.video),
      .livePhotos => asset.livePhotoVideoId.isNotNull() | _isKind(asset.checksum, filter),
      .screenshots => _isKind(asset.checksum, filter) | _isNamedScreenshot(asset.name, asset.type),
      .capturedByMe || .portrait => _isKind(asset.checksum, filter),
    };
  }

  Expression<bool> _fitsLocal($LocalAssetEntityTable asset, TimelineFilter filter) {
    final wishes = _db.albumWishEntity;
    // (a file that was not read yet has no checksum)
    final photo = coalesce([asset.checksum, asset.id]);
    return switch (filter) {
      .all => const Constant(true),
      .favorites => asset.isFavorite.equals(true),
      .edited => const Constant(false),
      .notInAlbum => asset.id.isNotInQuery(wishes.selectOnly()..addColumns([wishes.assetId])),
      .photos => asset.type.equalsValue(AssetType.image),
      .videos => asset.type.equalsValue(AssetType.video),
      .livePhotos => asset.playbackStyle.equalsValue(AssetPlaybackStyle.livePhoto) | _isKind(photo, filter),
      .screenshots => _isKind(photo, filter) | _isNamedScreenshot(asset.name, asset.type),
      .capturedByMe || .portrait => _isKind(photo, filter),
    };
  }

  /// The photos of a [filter] that is a kind, for the next time and all lists that are open
  Future<void> setKind(TimelineFilter filter, Iterable<BaseAsset> photos) async {
    final kinds = _db.photoKindEntity;
    final now = {for (final photo in photos) photo.checksum ?? photo.localId!};
    final before = await (kinds.select()..where((row) => row.kind.equals(filter.name))).map((row) => row.photo).get();
    final gone = before.where((photo) => !now.contains(photo)).toSet();
    final added = now.difference(before.toSet());
    if (gone.isEmpty && added.isEmpty) {
      return;
    }
    await _db.batch((batch) {
      for (final photo in gone) {
        batch.deleteWhere(kinds, (row) => row.kind.equals(filter.name) & row.photo.equals(photo));
      }
      batch.insertAll(kinds, [
        for (final photo in added) PhotoKindEntityCompanion.insert(photo: photo, kind: filter.name),
      ], mode: InsertMode.insertOrIgnore);
    });
  }

  /// Photos that Drime does not have yet, each with its folder. Only those whose content was read: the others may be in Drime
  /// already, or hidden there.
  Future<List<({LocalAsset asset, String folder})>> getOnlyOnPhone(String userId) async {
    final local = _db.localAssetEntity;
    final remote = _db.remoteAssetEntity;
    final query =
        local.select().join([
          innerJoin(_db.localAlbumAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(local.id)),
          innerJoin(_db.localAlbumEntity, _db.localAlbumEntity.id.equalsExp(_db.localAlbumAssetEntity.albumId)),
        ])..where(
          local.checksum.isNotNull() &
              local.id.isNotInQuery(_db.assumedLocalAsset.selectOnly()..addColumns([_db.assumedLocalAsset.assetId])) &
              notExistsQuery(
                remote.selectOnly()
                  ..addColumns([remote.id])
                  ..where(remote.checksum.equalsExp(local.checksum) & remote.ownerId.equals(userId)),
              ),
        );
    // (a photo is in one folder on Android)
    final found = <String, ({LocalAsset asset, String folder})>{};
    for (final row in await query.get()) {
      final asset = row.readTable(local).toDto();
      found[asset.id] ??= (asset: asset, folder: row.readTable(_db.localAlbumEntity).name);
    }
    return found.values.toList();
  }

  /// Everything, also the photos of albums that are excluded from All Photos
  TimelineQuery mainWithAllLocalAssets(List<String> userIds, GroupAssetsBy groupBy) =>
      _merged(userIds, groupBy, remoteFilter: _isTopOfStack, localFilter: (_) => const Constant(true));

  TimelineQuery _merged(
    List<String> userIds,
    GroupAssetsBy groupBy, {
    required MergedAsset$remoteFilter remoteFilter,
    required MergedAsset$localFilter localFilter,
    TimelineOrigin origin = .main,
  }) => (
    bucketSource: () =>
        _watchMainBucket(userIds, groupBy: groupBy, remoteFilter: remoteFilter, localFilter: localFilter),
    assetSource: (offset, count) => _getMainBucketAssets(
      userIds,
      offset: offset,
      count: count,
      remoteFilter: remoteFilter,
      localFilter: localFilter,
    ),
    origin: origin,
  );

  /// Whether an album that is excluded from All Photos keeps [asset] out of the main timeline
  Stream<bool> watchIsExcluded(BaseAsset asset) {
    final remoteId = asset.remoteId;
    final localId = asset.localId;
    final remote = _db.select(_db.excludedRemoteAsset)..where((row) => row.assetId.equalsNullable(remoteId));
    final local = _db.select(_db.excludedLocalAsset)..where((row) => row.assetId.equalsNullable(localId));
    final isExcluded = existsQuery(remote) | existsQuery(local);
    return _db.selectExpressions([isExcluded]).map((row) => row.read(isExcluded)!).watchSingle().distinct();
  }

  Stream<List<Bucket>> _watchMainBucket(
    List<String> userIds, {
    required MergedAsset$remoteFilter remoteFilter,
    required MergedAsset$localFilter localFilter,
    GroupAssetsBy groupBy = GroupAssetsBy.day,
  }) {
    if (groupBy == GroupAssetsBy.none || groupBy == GroupAssetsBy.auto) {
      throw UnsupportedError("$groupBy is not supported for watchMainBucket");
    }

    return _db.mergedAssetDrift
        .mergedBucket(userIds: userIds, groupBy: groupBy.index, remoteFilter: remoteFilter, localFilter: localFilter)
        .map((row) {
          final date = row.bucketDate!.truncateDate(groupBy);
          return TimeBucket(date: date, assetCount: row.assetCount);
        })
        .watch();
  }

  Future<List<BaseAsset>> _getMainBucketAssets(
    List<String> userIds, {
    required int offset,
    required int count,
    required MergedAsset$remoteFilter remoteFilter,
    required MergedAsset$localFilter localFilter,
  }) {
    return _db.mergedAssetDrift
        .mergedAsset(
          userIds: userIds,
          remoteFilter: remoteFilter,
          localFilter: localFilter,
          limit: (_) => Limit(count, offset),
        )
        .map((row) => row.toDto())
        .get();
  }

  TimelineQuery localAlbum(String albumId, GroupAssetsBy groupBy) => (
    bucketSource: () => _watchLocalAlbumBucket(albumId, groupBy: groupBy),
    assetSource: (offset, count) => _getLocalAlbumBucketAssets(albumId, offset: offset, count: count),
    origin: TimelineOrigin.localAlbum,
  );

  Stream<List<Bucket>> _watchLocalAlbumBucket(String albumId, {GroupAssetsBy groupBy = GroupAssetsBy.day}) {
    final isGrouped = groupBy != GroupAssetsBy.none;
    final query = _db.mergedAssetDrift.localAlbumBucket(
      albumId: albumId,
      groupBy: isGrouped ? groupBy.index : GroupAssetsBy.day.index,
    );
    if (!isGrouped) {
      return query.watch().map((rows) => _generateBuckets(rows.map((row) => row.assetCount).sum));
    }

    return query
        .map((row) => TimeBucket(date: row.bucketDate!.truncateDate(groupBy), assetCount: row.assetCount))
        .watch();
  }

  Future<List<BaseAsset>> _getLocalAlbumBucketAssets(String albumId, {required int offset, required int count}) {
    return _db.mergedAssetDrift
        .localAlbumAsset(albumId: albumId, limit: (_, _) => Limit(count, offset))
        .map((row) => row.toDto())
        .get();
  }

  TimelineQuery remoteAlbum(String albumId, GroupAssetsBy groupBy) => (
    bucketSource: () => _watchRemoteAlbumBucket(albumId, groupBy: groupBy),
    assetSource: (offset, count) =>
        _getRemoteAlbumBucketAssets(albumId, groupBy: groupBy, offset: offset, count: count),
    origin: TimelineOrigin.remoteAlbum,
  );

  Stream<List<Bucket>> _watchRemoteAlbumBucket(String albumId, {GroupAssetsBy groupBy = GroupAssetsBy.day}) {
    if (groupBy == GroupAssetsBy.none) {
      return _db.remoteAlbumAssetEntity
          .count(where: (row) => row.albumId.equals(albumId))
          .map(_generateBuckets)
          .watch()
          .map((results) => results.isNotEmpty ? results.first : const <Bucket>[])
          .handleError((error) => const <Bucket>[]);
    }

    return (_db.remoteAlbumEntity.select()..where((row) => row.id.equals(albumId)))
        .watch()
        .switchMap((albums) {
          if (albums.isEmpty) {
            return Stream.value(const <Bucket>[]);
          }

          final album = albums.first;
          final isAscending = album.order == AlbumAssetOrder.asc;
          final assetCountExp = _db.remoteAssetEntity.id.count();
          final dateExp = _db.remoteAssetEntity.effectiveCreatedAt(groupBy);

          final query = _db.remoteAssetEntity.selectOnly()
            ..addColumns([assetCountExp, dateExp])
            ..join([
              innerJoin(
                _db.remoteAlbumAssetEntity,
                _db.remoteAlbumAssetEntity.assetId.equalsExp(_db.remoteAssetEntity.id),
                useColumns: false,
              ),
            ])
            ..where(_db.remoteAssetEntity.deletedAt.isNull() & _db.remoteAlbumAssetEntity.albumId.equals(albumId))
            ..groupBy([dateExp]);

          if (isAscending) {
            query.orderBy([OrderingTerm.asc(dateExp)]);
          } else {
            query.orderBy([OrderingTerm.desc(dateExp)]);
          }

          return query.map((row) {
            final timeline = row.read(dateExp)!.truncateDate(groupBy);
            final assetCount = row.read(assetCountExp)!;
            return TimeBucket(date: timeline, assetCount: assetCount);
          }).watch();
        })
        // If there's an error (e.g., album was deleted), return empty buckets
        .handleError((error) => const <Bucket>[]);
  }

  Future<List<BaseAsset>> _getRemoteAlbumBucketAssets(
    String albumId, {
    required int offset,
    required int count,
    GroupAssetsBy groupBy = GroupAssetsBy.day,
  }) async {
    final albumData = await (_db.remoteAlbumEntity.select()..where((row) => row.id.equals(albumId))).getSingleOrNull();

    // If album doesn't exist (was deleted), return empty list
    if (albumData == null) {
      return const <BaseAsset>[];
    }

    final isAscending = albumData.order == AlbumAssetOrder.asc;

    // Correlated subquery picks the first matching local asset by checksum,
    // avoiding fan-out when the same photo exists in multiple device albums (#23273).
    final localId = subqueryExpression<String>(
      _db.localAssetEntity.selectOnly()
        ..addColumns([_db.localAssetEntity.id])
        ..where(_db.localAssetEntity.checksum.equalsExp(_db.remoteAssetEntity.checksum))
        ..limit(1),
    );

    final query = _db.remoteAssetEntity.select().addColumns([localId]).join([
      innerJoin(
        _db.remoteAlbumAssetEntity,
        _db.remoteAlbumAssetEntity.assetId.equalsExp(_db.remoteAssetEntity.id),
        useColumns: false,
      ),
    ])..where(_db.remoteAssetEntity.deletedAt.isNull() & _db.remoteAlbumAssetEntity.albumId.equals(albumId));

    query.orderBy(
      _assetDateOrder(groupBy, ascending: isAscending).map((order) => order(_db.remoteAssetEntity)).toList(),
    );

    query.limit(count, offset: offset);

    return query.map((row) => row.readTable(_db.remoteAssetEntity).toDto(localId: row.read(localId))).get();
  }

  TimelineQuery fromAssets(List<BaseAsset> assets, TimelineOrigin origin) => (
    bucketSource: () => Stream.value(_generateBuckets(assets.length)),
    assetSource: (offset, count) => Future.value(assets.skip(offset).take(count).toList(growable: false)),
    origin: origin,
  );

  TimelineQuery fromAssetStream(List<BaseAsset> Function() getAssets, Stream<int> assetCount, TimelineOrigin origin) =>
      (
        bucketSource: () async* {
          yield _generateBuckets(getAssets().length);
          yield* assetCount.map(_generateBuckets);
        },
        assetSource: (offset, count) {
          final assets = getAssets();
          return Future.value(assets.skip(offset).take(count).toList(growable: false));
        },
        origin: origin,
      );

  /// By day, newest first. What is hidden or deleted meanwhile leaves the list at once, and comes back when that is
  /// undone. [updates] (a broadcast stream) replaces the photos, without a new timeline: that would lose the place in it.
  TimelineQuery fromAssetsWithBuckets(
    List<BaseAsset> assets,
    TimelineOrigin origin, {
    Stream<List<BaseAsset>> updates = const Stream.empty(),
  }) {
    var all = assets;
    var shown = const <BaseAsset>[];

    return (
      bucketSource: () => Stream<void>.value(null)
          .merge(updates.map<void>((photos) => all = photos))
          .merge(
            _db
                .tableUpdates(TableUpdateQuery.onAllTables([_db.remoteAssetEntity, _db.localAssetEntity]))
                .map<void>((_) {}),
          )
          .asyncMapBuffer((_) => _stillThere(all))
          .distinct(const ListEquality<BaseAsset>().equals)
          .map((photos) {
            shown = photos.sorted((a, b) => b.createdAt.compareTo(a.createdAt));
            final days = <DateTime, int>{};
            for (final photo in shown) {
              final time = photo.createdAt.toLocal();
              days.update(DateTime(time.year, time.month, time.day), (count) => count + 1, ifAbsent: () => 1);
            }
            return [for (final MapEntry(:key, :value) in days.entries) TimeBucket(date: key, assetCount: value)];
          }),
      assetSource: (offset, count) => Future.value(shown.skip(offset).take(count).toList(growable: false)),
      origin: origin,
    );
  }

  Future<List<BaseAsset>> _stillThere(List<BaseAsset> assets) async {
    final remote = _db.remoteAssetEntity;
    final local = _db.localAssetEntity;
    final there = <String>{};
    // SQLite takes no more than 32,766 of them at once
    for (final some in assets.slices(10000)) {
      final remoteIds = [for (final asset in some.whereType<RemoteAsset>()) asset.id];
      final localIds = [for (final asset in some.whereType<LocalAsset>()) asset.id];
      if (remoteIds.isNotEmpty) {
        final query = remote.selectOnly()
          ..addColumns([remote.id])
          ..where(
            remote.id.isIn(remoteIds) &
                remote.deletedAt.isNull() &
                remote.visibility.equalsValue(AssetVisibility.timeline),
          );
        there.addAll(await query.map((row) => 'r${row.read(remote.id)}').get());
      }
      if (localIds.isNotEmpty) {
        final query = local.selectOnly()
          ..addColumns([local.id])
          ..where(local.id.isIn(localIds));
        there.addAll(await query.map((row) => 'l${row.read(local.id)}').get());
      }
    }
    return [
      for (final asset in assets)
        if (there.contains(switch (asset) {
          RemoteAsset(:final id) => 'r$id',
          LocalAsset(:final id) => 'l$id',
        }))
          asset,
    ];
  }

  TimelineQuery remote(String ownerId, GroupAssetsBy groupBy) => _remoteQueryBuilder(
    filter: (row) =>
        row.deletedAt.isNull() & row.visibility.equalsValue(AssetVisibility.timeline) & row.ownerId.equals(ownerId),
    groupBy: groupBy,
    origin: TimelineOrigin.remoteAssets,
  );

  TimelineQuery recentlyAdded(String userId, GroupAssetsBy groupBy) => _remoteQueryBuilder(
    filter: (row) =>
        row.uploadedAt.isNotNull() &
        row.deletedAt.isNull() &
        row.ownerId.equals(userId) &
        row.visibility.equalsValue(AssetVisibility.timeline),
    origin: TimelineOrigin.recentlyAdded,
    groupBy: groupBy,
    sortBy: SortAssetsBy.uploaded,
  );

  /// Also those that are only on this phone, as on the iPhone
  TimelineQuery favorite(String userId, GroupAssetsBy groupBy) => _merged(
    [userId],
    groupBy,
    remoteFilter: (rae, _) => _fitsRemote(rae, .favorites),
    localFilter: (lae) => _fitsLocal(lae, .favorites),
    origin: .favorite,
  );

  TimelineQuery trash(String userId, GroupAssetsBy groupBy) => _remoteQueryBuilder(
    filter: (row) => row.deletedAt.isNotNull() & row.ownerId.equals(userId),
    groupBy: groupBy,
    origin: TimelineOrigin.trash,
    joinLocal: true,
  );

  TimelineQuery locked(String userId, GroupAssetsBy groupBy) => (
    bucketSource: () => _watchLockedBucket(userId, groupBy),
    assetSource: (offset, count) => _db.mergedAssetDrift
        .lockedAsset(userId: userId, limit: (_) => Limit(count, offset))
        .map(
          (row) => switch (row.toDto()) {
            final RemoteAsset asset => asset.copyWith(visibility: AssetVisibility.locked),
            final asset => asset,
          },
        )
        .get(),
    origin: TimelineOrigin.lockedFolder,
  );

  Stream<List<Bucket>> _watchLockedBucket(String userId, GroupAssetsBy groupBy) {
    final isGrouped = groupBy != GroupAssetsBy.none;
    return _db.mergedAssetDrift
        .lockedBucket(groupBy: (isGrouped ? groupBy : GroupAssetsBy.day).index, userId: userId)
        .watch()
        .map(
          (rows) => isGrouped
              ? [
                  for (final row in rows)
                    TimeBucket(date: row.bucketDate!.truncateDate(groupBy), assetCount: row.assetCount),
                ]
              : _generateBuckets(rows.fold(0, (sum, row) => sum + row.assetCount)),
        );
  }

  TimelineQuery video(String userId, GroupAssetsBy groupBy) => _merged(
    [userId],
    groupBy,
    remoteFilter: (rae, _) => _fitsRemote(rae, .videos),
    localFilter: (lae) => _fitsLocal(lae, .videos),
    origin: .video,
  );

  TimelineQuery place(String userId, String place, GroupAssetsBy groupBy) => (
    bucketSource: () => _watchPlaceBucket(userId, place, groupBy: groupBy),
    assetSource: (offset, count) =>
        _getPlaceBucketAssets(userId, place, groupBy: groupBy, offset: offset, count: count),
    origin: TimelineOrigin.place,
  );

  TimelineQuery person(String userId, String personId, GroupAssetsBy groupBy) => (
    bucketSource: () => _watchPersonBucket(userId, personId, groupBy: groupBy),
    assetSource: (offset, count) => _getPersonBucketAssets(userId, personId, offset: offset, count: count),
    origin: TimelineOrigin.person,
  );

  Expression<bool> _accessibleAssetFilter(String userId, [$RemoteAssetEntityTable? table]) {
    final remote = table ?? _db.remoteAssetEntity;
    final partnerIds = _db.partnerEntity.selectOnly()
      ..addColumns([_db.partnerEntity.sharedById])
      ..where(_db.partnerEntity.sharedWithId.equals(userId));
    final albumAssetIds = _db.remoteAlbumAssetEntity.selectOnly()..addColumns([_db.remoteAlbumAssetEntity.assetId]);
    return remote.ownerId.equals(userId) | remote.ownerId.isInQuery(partnerIds) | remote.id.isInQuery(albumAssetIds);
  }

  Expression<bool> _placeAssetFilter(String userId, String place) =>
      _db.remoteExifEntity.city.equals(place) &
      _accessibleAssetFilter(userId) &
      _db.remoteAssetEntity.deletedAt.isNull() &
      _db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.timeline);

  Stream<List<Bucket>> _watchPlaceBucket(String userId, String place, {GroupAssetsBy groupBy = GroupAssetsBy.day}) {
    if (groupBy == GroupAssetsBy.none) {
      // TODO: implement GroupAssetBy for place
      throw UnsupportedError("GroupAssetsBy.none is not supported for watchPlaceBucket");
    }

    final assetCountExp = _db.remoteAssetEntity.id.count();
    final dateExp = _db.remoteAssetEntity.effectiveCreatedAt(groupBy);

    final query = _db.remoteAssetEntity.selectOnly()
      ..addColumns([assetCountExp, dateExp])
      ..join([
        innerJoin(
          _db.remoteExifEntity,
          _db.remoteExifEntity.assetId.equalsExp(_db.remoteAssetEntity.id),
          useColumns: false,
        ),
      ])
      ..where(_placeAssetFilter(userId, place))
      ..groupBy([dateExp])
      ..orderBy([OrderingTerm.desc(dateExp)]);

    return query.map((row) {
      final timeline = row.read(dateExp)!.truncateDate(groupBy);
      final assetCount = row.read(assetCountExp)!;
      return TimeBucket(date: timeline, assetCount: assetCount);
    }).watch();
  }

  Future<List<BaseAsset>> _getPlaceBucketAssets(
    String userId,
    String place, {
    required int offset,
    required int count,
    GroupAssetsBy groupBy = GroupAssetsBy.day,
  }) {
    final query =
        _db.remoteAssetEntity.select().join([
            innerJoin(
              _db.remoteExifEntity,
              _db.remoteExifEntity.assetId.equalsExp(_db.remoteAssetEntity.id),
              useColumns: false,
            ),
          ])
          ..where(_placeAssetFilter(userId, place))
          ..orderBy(_assetDateOrder(groupBy).map((order) => order(_db.remoteAssetEntity)).toList())
          ..limit(count, offset: offset);
    return query.map((row) => row.readTable(_db.remoteAssetEntity).toDto()).get();
  }

  Expression<bool> _personAssetFilter(String userId, $RemoteAssetEntityTable remote) =>
      _accessibleAssetFilter(userId, remote) &
      remote.deletedAt.isNull() &
      remote.visibility.equalsValue(AssetVisibility.timeline);

  Stream<List<Bucket>> _watchPersonBucket(String userId, String personId, {GroupAssetsBy groupBy = GroupAssetsBy.day}) {
    final isGrouped = groupBy != GroupAssetsBy.none;
    return _db.mergedAssetDrift
        .personBucket(
          groupBy: (isGrouped ? groupBy : GroupAssetsBy.day).index,
          personId: personId,
          remoteFilter: (remote) => _personAssetFilter(userId, remote),
        )
        .watch()
        .map(
          (rows) => isGrouped
              ? [
                  for (final row in rows)
                    TimeBucket(date: row.bucketDate!.truncateDate(groupBy), assetCount: row.assetCount),
                ]
              : _generateBuckets(rows.fold(0, (sum, row) => sum + row.assetCount)),
        );
  }

  Future<List<BaseAsset>> _getPersonBucketAssets(
    String userId,
    String personId, {
    required int offset,
    required int count,
  }) => _db.mergedAssetDrift
      .personAsset(
        personId: personId,
        remoteFilter: (remote) => _personAssetFilter(userId, remote),
        limit: (_, _) => Limit(count, offset),
      )
      .map((row) => row.toDto())
      .get();

  /// Creates a geographic map query that can dynamically filter on changing [TimelineMapOptions]
  /// (most notably the active map bounds)
  TimelineQuery geographicMap(
    List<String> userIds,
    TimelineMapOptions Function() currentOptions,
    Stream<TimelineMapOptions> optionsStream,
    GroupAssetsBy groupBy,
  ) => (
    bucketSource: () => Stream.value(currentOptions())
        .followedBy(optionsStream)
        .switchMap(
          // Any error would kill the stream for all options; make sure the stream stays alive
          (options) => _watchMapBucket(userIds, options, groupBy: groupBy).handleError((_) {}),
        ),
    assetSource: (offset, count) => _getMapBucketAssets(userIds, currentOptions(), offset: offset, count: count),
    origin: TimelineOrigin.map,
  );

  Stream<List<Bucket>> _watchMapBucket(
    List<String> userId,
    TimelineMapOptions options, {
    GroupAssetsBy groupBy = GroupAssetsBy.day,
  }) {
    if (groupBy == GroupAssetsBy.none) {
      // TODO: Support GroupAssetsBy.none
      throw UnsupportedError("GroupAssetsBy.none is not supported for _watchMapBucket");
    }

    final assetCountExp = _db.remoteAssetEntity.id.count();
    final dateExp = _db.remoteAssetEntity.effectiveCreatedAt(groupBy);

    final query = _db.remoteAssetEntity.selectOnly()
      ..addColumns([assetCountExp, dateExp])
      ..join([
        innerJoin(
          _db.remoteExifEntity,
          _db.remoteExifEntity.assetId.equalsExp(_db.remoteAssetEntity.id),
          useColumns: false,
        ),
      ])
      ..where(
        _db.isOnMap(userId, options.albumId) &
            _db.remoteExifEntity.inBounds(options.bounds) &
            _db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.timeline) &
            _db.remoteAssetEntity.deletedAt.isNull(),
      )
      ..groupBy([dateExp])
      ..orderBy([OrderingTerm.desc(dateExp)]);

    if (options.onlyFavorites) {
      query.where(_db.remoteAssetEntity.isFavorite.equals(true));
    }

    final timeRange = options.timeRange;

    final hasCustomRange = timeRange.from != null || timeRange.to != null;

    if (hasCustomRange) {
      if (timeRange.from != null) {
        query.where(_db.remoteAssetEntity.createdAt.isBiggerOrEqualValue(timeRange.from!));
      }

      if (timeRange.to != null) {
        query.where(_db.remoteAssetEntity.createdAt.isSmallerOrEqualValue(timeRange.to!));
      }
    } else if (options.relativeDays > 0) {
      final cutoffDate = DateTime.now().toUtc().subtract(Duration(days: options.relativeDays));

      query.where(_db.remoteAssetEntity.createdAt.isBiggerOrEqualValue(cutoffDate));
    }

    return query.map((row) {
      final timeline = row.read(dateExp)!.truncateDate(groupBy);
      final assetCount = row.read(assetCountExp)!;
      return TimeBucket(date: timeline, assetCount: assetCount);
    }).watch();
  }

  Future<List<BaseAsset>> _getMapBucketAssets(
    List<String> userId,
    TimelineMapOptions options, {
    required int offset,
    required int count,
  }) {
    final query =
        _db.remoteAssetEntity.select().join([
            innerJoin(
              _db.remoteExifEntity,
              _db.remoteExifEntity.assetId.equalsExp(_db.remoteAssetEntity.id),
              useColumns: false,
            ),
          ])
          ..where(
            _db.isOnMap(userId, options.albumId) &
                _db.remoteExifEntity.inBounds(options.bounds) &
                _db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.timeline) &
                _db.remoteAssetEntity.deletedAt.isNull(),
          )
          ..orderBy([OrderingTerm.desc(_db.remoteAssetEntity.createdAt)])
          ..limit(count, offset: offset);

    if (options.onlyFavorites) {
      query.where(_db.remoteAssetEntity.isFavorite.equals(true));
    }

    final timeRange = options.timeRange;

    final hasCustomRange = timeRange.from != null || timeRange.to != null;

    if (hasCustomRange) {
      if (timeRange.from != null) {
        query.where(_db.remoteAssetEntity.createdAt.isBiggerOrEqualValue(timeRange.from!));
      }

      if (timeRange.to != null) {
        query.where(_db.remoteAssetEntity.createdAt.isSmallerOrEqualValue(timeRange.to!));
      }
    } else if (options.relativeDays > 0) {
      final cutoffDate = DateTime.now().toUtc().subtract(Duration(days: options.relativeDays));

      query.where(_db.remoteAssetEntity.createdAt.isBiggerOrEqualValue(cutoffDate));
    }

    return query.map((row) => row.readTable(_db.remoteAssetEntity).toDto()).get();
  }

  @pragma('vm:prefer-inline')
  TimelineQuery _remoteQueryBuilder({
    required Expression<bool> Function($RemoteAssetEntityTable row) filter,
    required TimelineOrigin origin,
    GroupAssetsBy groupBy = GroupAssetsBy.day,
    bool joinLocal = false,
    SortAssetsBy sortBy = SortAssetsBy.taken,
  }) {
    return (
      bucketSource: () => _watchRemoteBucket(filter: filter, groupBy: groupBy, sortBy: sortBy),
      assetSource: (offset, count) =>
          _getRemoteAssets(filter: filter, offset: offset, count: count, joinLocal: joinLocal, sortBy: sortBy),
      origin: origin,
    );
  }

  Stream<List<Bucket>> _watchRemoteBucket({
    required Expression<bool> Function($RemoteAssetEntityTable row) filter,
    GroupAssetsBy groupBy = GroupAssetsBy.day,
    SortAssetsBy sortBy = SortAssetsBy.taken,
  }) {
    if (groupBy == GroupAssetsBy.none) {
      final query = _db.remoteAssetEntity.count(where: filter);
      return query.map(_generateBuckets).watchSingle();
    }

    final assetCountExp = _db.remoteAssetEntity.id.count();
    final dateExp = _db.remoteAssetEntity.effectiveCreatedAt(groupBy, sortBy: sortBy);

    final query = _db.remoteAssetEntity.selectOnly()
      ..addColumns([assetCountExp, dateExp])
      ..where(filter(_db.remoteAssetEntity))
      ..groupBy([dateExp])
      ..orderBy([OrderingTerm.desc(dateExp)]);

    return query.map((row) {
      final timeline = row.read(dateExp)!.truncateDate(groupBy);
      final assetCount = row.read(assetCountExp)!;
      return TimeBucket(date: timeline, assetCount: assetCount);
    }).watch();
  }

  @pragma('vm:prefer-inline')
  Future<List<BaseAsset>> _getRemoteAssets({
    required Expression<bool> Function($RemoteAssetEntityTable row) filter,
    required int offset,
    required int count,
    bool joinLocal = false,
    SortAssetsBy sortBy = SortAssetsBy.taken,
  }) {
    if (joinLocal) {
      final query =
          _db.remoteAssetEntity.select().join([
              leftOuterJoin(
                _db.localAssetEntity,
                _db.remoteAssetEntity.checksum.equalsExp(_db.localAssetEntity.checksum),
                useColumns: false,
              ),
            ])
            ..addColumns([_db.localAssetEntity.id])
            ..where(filter(_db.remoteAssetEntity))
            ..orderBy([
              OrderingTerm.desc(
                sortBy == SortAssetsBy.uploaded ? _db.remoteAssetEntity.uploadedAt : _db.remoteAssetEntity.createdAt,
              ),
            ])
            ..limit(count, offset: offset);

      return query
          .map((row) => row.readTable(_db.remoteAssetEntity).toDto(localId: row.read(_db.localAssetEntity.id)))
          .get();
    } else {
      final query = _db.remoteAssetEntity.select()
        ..where(filter)
        ..orderBy([(row) => OrderingTerm.desc(sortBy == SortAssetsBy.uploaded ? row.uploadedAt : row.createdAt)])
        ..limit(count, offset: offset);

      return query.map((row) => row.toDto()).get();
    }
  }
}

List<Bucket> _generateBuckets(int count) => count == 0 ? const [] : [Bucket(assetCount: count)];

List<OrderingTerm Function($RemoteAssetEntityTable)> _assetDateOrder(GroupAssetsBy groupBy, {bool ascending = false}) {
  OrderingTerm order(Expression<Object> exp) => ascending ? OrderingTerm.asc(exp) : OrderingTerm.desc(exp);
  return [
    if (groupBy != GroupAssetsBy.none) (row) => order(row.effectiveCreatedAt(groupBy)),
    (row) => order(row.createdAt),
  ];
}

extension on Expression<DateTime> {
  Expression<String> dateFmt(GroupAssetsBy groupBy, {bool toLocal = false}) {
    // DateTimes are stored in UTC, so we need to convert them to local time inside the query before formatting
    // to create the correct time bucket when toLocal is true
    // toLocal is false for remote assets where localDateTime is already in the correct timezone
    final localTimeExp = toLocal ? modify(const DateTimeModifier.localTime()) : this;
    return switch (groupBy) {
      GroupAssetsBy.day || GroupAssetsBy.auto => localTimeExp.date,
      GroupAssetsBy.month => localTimeExp.strftime("%Y-%m"),
      GroupAssetsBy.none => throw ArgumentError("GroupAssetsBy.none is not supported for date formatting"),
    };
  }
}

extension on $RemoteAssetEntityTable {
  Expression<String> effectiveCreatedAt(GroupAssetsBy groupBy, {SortAssetsBy sortBy = SortAssetsBy.taken}) {
    if (sortBy == SortAssetsBy.uploaded) {
      return uploadedAt.dateFmt(groupBy, toLocal: true);
    }

    return coalesce([localDateTime.dateFmt(groupBy), createdAt.dateFmt(groupBy, toLocal: true)]);
  }
}

extension on String {
  DateTime truncateDate(GroupAssetsBy groupBy) {
    final format = switch (groupBy) {
      GroupAssetsBy.day || GroupAssetsBy.auto => "y-M-d",
      GroupAssetsBy.month => "y-M",
      GroupAssetsBy.none => throw ArgumentError("GroupAssetsBy.none is not supported for date formatting"),
    };
    return DateFormat(format, 'en').parse(this);
  }
}

extension MergedAssetResultDomainExtension on MergedAssetResult {
  BaseAsset toDto() => remoteId != null && ownerId != null
      ? RemoteAsset(
          id: remoteId!,
          localId: localId,
          name: name,
          ownerId: ownerId!,
          checksum: checksum,
          type: type,
          createdAt: createdAt,
          updatedAt: updatedAt,
          uploadedAt: uploadedAt,
          thumbHash: thumbHash,
          width: width,
          height: height,
          isFavorite: isFavorite,
          durationMs: durationMs,
          livePhotoVideoId: livePhotoVideoId,
          stackId: stackId,
          isEdited: isEdited,
        )
      : LocalAsset(
          id: localId!,
          remoteId: remoteId,
          name: name,
          checksum: checksum,
          type: type,
          createdAt: createdAt,
          updatedAt: updatedAt,
          width: width,
          height: height,
          isFavorite: isFavorite,
          durationMs: durationMs,
          orientation: orientation,
          playbackStyle: AssetPlaybackStyle.values[playbackStyle],
          cloudId: iCloudId,
          latitude: latitude,
          longitude: longitude,
          adjustmentTime: adjustmentTime,
          isEdited: isEdited,
        );
}
