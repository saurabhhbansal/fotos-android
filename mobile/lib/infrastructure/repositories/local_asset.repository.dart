import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/album.dart';
import 'package:immich_mobile/data/db/main/table/local/album.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/hidden_here.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/likely_same_asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/phone_detail.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/utils/same_photo.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.drift.dart';
import 'package:maplibre_gl/maplibre_gl.dart' show LatLng;

class RemovalCandidatesResult {
  final List<LocalAsset> assets;
  final int totalBytes;

  const RemovalCandidatesResult({required this.assets, required this.totalBytes});
}

/// A photo on this phone, and the folder it is in
typedef PhoneFile = ({LocalAsset asset, String? folder});

/// One of several files with the same content
typedef PhoneCopy = ({LocalAsset asset, List<String> folders, bool isBackedUp});

@DriftAccessor()
class LocalAssetRepository extends DatabaseAccessor<Drift> with $LocalAssetRepositoryMixin {
  LocalAssetRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  SingleOrNullSelectable<LocalAsset?> _assetSelectable(String id) {
    final query =
        _db.localAssetEntity.select().addColumns([_db.remoteAssetEntity.id]).join([
            leftOuterJoin(
              _db.remoteAssetEntity,
              _db.localAssetEntity.checksum.equalsExp(_db.remoteAssetEntity.checksum) &
                  _db.remoteAssetEntity.ownerId.isInQuery(
                    _db.selectOnly(_db.authUserEntity)
                      ..addColumns([_db.authUserEntity.id])
                      ..limit(1),
                  ),
              useColumns: false,
            ),
          ])
          ..where(_db.localAssetEntity.id.equals(id))
          ..limit(1);

    return query.map((row) {
      final asset = row.readTable(_db.localAssetEntity).toDto();
      return asset.copyWith(remoteId: row.read(_db.remoteAssetEntity.id));
    });
  }

  Future<LocalAsset?> get(String id) => _assetSelectable(id).getSingleOrNull();

  Future<List<LocalAsset?>> getByChecksum(String checksum) {
    final query = _db.localAssetEntity.select()..where((lae) => lae.checksum.equals(checksum));

    return query.map((row) => row.toDto()).get();
  }

  /// The photos that are only on this phone, by the name search and people know them by
  Future<Map<String, LocalAsset>> getOnlyHere(Iterable<String> phoneIds) async {
    final (local, only) = (_db.localAssetEntity, _db.phoneOnlyAsset);
    final found = <String, LocalAsset>{};
    for (final slice in phoneIds.toSet().slices(kDriftMaxChunk)) {
      final query = local.select().join([innerJoin(only, only.assetId.equalsExp(local.id))])
        ..where(only.faceAssetId.isIn(slice));
      for (final row in await query.get()) {
        found[row.readTable(only).faceAssetId!] = row.readTable(local).toDto();
      }
    }
    return found;
  }

  /// Photos that are only on this phone and were not looked into yet, the latest first, each with the place that somebody
  /// chose for it
  Future<List<({String id, String checksum, LatLng? place})>> getUnread(int most) async {
    final (local, only, details) = (_db.localAssetEntity, _db.phoneOnlyAsset, _db.phoneDetailEntity);
    final waiting = _db.waitingChangeEntity;
    final query =
        local.selectOnly().join([
            innerJoin(only, only.assetId.equalsExp(local.id), useColumns: false),
            leftOuterJoin(details, details.checksum.equalsExp(local.checksum), useColumns: false),
            leftOuterJoin(waiting, waiting.assetId.equalsExp(local.id), useColumns: false),
          ])
          ..addColumns([local.id, local.checksum, waiting.latitude, waiting.longitude])
          ..where(details.checksum.isNull())
          ..orderBy([OrderingTerm.desc(local.createdAt)])
          ..limit(most);
    return query
        .map(
          (row) => (
            id: row.read(local.id)!,
            checksum: row.read(local.checksum)!,
            place: switch ((row.read(waiting.latitude), row.read(waiting.longitude))) {
              (final latitude?, final longitude?) => LatLng(latitude, longitude),
              _ => null,
            },
          ),
        )
        .get();
  }

  Future<void> keepDetails(List<PhoneDetailEntityCompanion> details) =>
      _db.batch((batch) => batch.insertAll(_db.phoneDetailEntity, details, mode: InsertMode.insertOrReplace));

  /// IDs of the files on this phone with one of these contents
  Future<List<String>> getIdsByChecksums(Iterable<String> checksums) async {
    final local = _db.localAssetEntity;
    final found = <String>[];
    for (final slice in checksums.toSet().slices(kDriftMaxChunk)) {
      final query = local.selectOnly()
        ..addColumns([local.id])
        ..where(local.checksum.isIn(slice))
        ..orderBy([OrderingTerm.asc(local.id)]);
      found.addAll(await query.map((row) => row.read(local.id)!).get());
    }
    return found;
  }

  /// These files, each with its folder
  Future<List<PhoneFile>> getFiles(Iterable<String> ids) async {
    final (local, albums, inAlbum) = (_db.localAssetEntity, _db.localAlbumEntity, _db.localAlbumAssetEntity);
    final found = <String, PhoneFile>{};
    for (final slice in ids.toSet().slices(kDriftMaxChunk)) {
      final query =
          local.select().join([
              leftOuterJoin(inAlbum, inAlbum.assetId.equalsExp(local.id), useColumns: false),
              leftOuterJoin(albums, albums.id.equalsExp(inAlbum.albumId)),
            ])
            ..where(local.id.isIn(slice))
            ..orderBy([OrderingTerm.asc(albums.name), OrderingTerm.asc(local.id)]);
      for (final row in await query.get()) {
        final asset = row.readTable(local).toDto();
        found[asset.id] ??= (asset: asset, folder: row.readTableOrNull(albums)?.name);
      }
    }
    return found.values.toList();
  }

  Stream<LocalAsset?> watch(String id) => _assetSelectable(id).watchSingleOrNull();

  Future<void> updateHashes(Map<String, String> hashes) {
    if (hashes.isEmpty) {
      return Future.value();
    }

    return _db.batch((batch) async {
      for (final entry in hashes.entries) {
        batch.update(
          _db.localAssetEntity,
          LocalAssetEntityCompanion(checksum: Value(entry.value)),
          where: (e) => e.id.equals(entry.key),
        );
      }
    });
  }

  /// Finds out by name which photos are probably in Drime ([SamePhoto]), so that they show and count once before their
  /// content was compared.
  Future<void> findLikelySame() async {
    final (local, remote, exif, likely) = (
      _db.localAssetEntity,
      _db.remoteAssetEntity,
      _db.remoteExifEntity,
      _db.likelySameAssetEntity,
    );
    // photos that are the same on both sides already
    final same = _db.alias(remote, 'same');
    final read = _db.alias(local, 'read');
    final isInDrime = existsQuery(
      same.selectOnly()
        ..addColumns([same.id])
        ..where(same.checksum.equalsExp(local.checksum)),
    );
    final isOnPhone = existsQuery(
      read.selectOnly()
        ..addColumns([read.id])
        ..where(read.checksum.equalsExp(remote.checksum)),
    );
    final hasNoHash = remote.checksum.like('drime:%');
    final isListed =
        remote.deletedAt.isNull() &
        remote.visibility.equalsValue(AssetVisibility.hidden).not() &
        remote.ownerId.isInQuery(_db.selectOnly(_db.authUserEntity)..addColumns([_db.authUserEntity.id]));

    await _db.transaction(() async {
      final unknown =
          await (remote.selectOnly()
                ..addColumns([remote.id])
                ..where(isListed & hasNoHash)
                ..limit(1))
              .get();
      final phone =
          await (local.select()
                ..where((row) => unknown.isEmpty ? row.checksum.isNull() : row.checksum.isNull() | isInDrime.not()))
              .map(
                (row) => (
                  id: row.id,
                  name: row.name,
                  isVideo: row.type == AssetType.video,
                  size: row.size,
                  taken: row.createdAt,
                  isRead: row.checksum != null,
                ),
              )
              .get();
      var found = const <String, String>{};
      if (phone.isNotEmpty) {
        final query = remote.selectOnly()
          ..addColumns([remote.id, remote.name, remote.type, remote.createdAt, exif.fileSize, hasNoHash])
          ..join([leftOuterJoin(exif, exif.assetId.equalsExp(remote.id), useColumns: false)])
          ..where(isListed & isOnPhone.not());
        final drime = await query
            .map(
              (row) => (
                id: row.read(remote.id)!,
                name: row.read(remote.name)!,
                isVideo: row.readWithConverter<AssetType, int>(remote.type) == AssetType.video,
                size: row.read(exif.fileSize),
                taken: row.read(remote.createdAt)!,
                isRead: !row.read(hasNoHash)!,
              ),
            )
            .get();
        found = SamePhoto.match(phone, drime);
      }
      final before = {for (final row in await likely.select().get()) row.assetId: row.remoteId};
      if (const MapEquality<String, String>().equals(before, found)) {
        return;
      }
      await _db.batch((batch) {
        for (final id in before.keys.where((id) => !found.containsKey(id))) {
          batch.deleteWhere(likely, (row) => row.assetId.equals(id));
        }
        batch.insertAllOnConflictUpdate(likely, [
          for (final MapEntry(:key, :value) in found.entries)
            if (before[key] != value) LikelySameAssetEntityCompanion.insert(assetId: key, remoteId: value),
        ]);
      });
    });
  }

  Future<void> deleteAssets(List<String> ids) {
    if (ids.isEmpty) {
      return Future.value();
    }

    return _db.batch((batch) {
      for (final id in ids) {
        batch.deleteWhere(_db.localAssetEntity, (e) => e.id.equals(id));
      }
    });
  }

  Future<LocalAsset?> getById(String id) {
    final query = _db.localAssetEntity.select()..where((lae) => lae.id.equals(id));

    return query.map((row) => row.toDto()).getSingleOrNull();
  }

  Future<int> getCount() {
    return _db.managers.localAssetEntity.count();
  }

  Future<Set<String>> getChecksums() async {
    final checksum = _db.localAssetEntity.checksum;
    final query = _db.localAssetEntity.selectOnly(distinct: true)
      ..addColumns([checksum])
      ..where(checksum.isNotNull());
    return (await query.map((row) => row.read(checksum)!).get()).toSet();
  }

  /// IDs of those with this name whose content was not read yet
  Future<List<String>> getUnhashed(String name) {
    final query = _db.localAssetEntity.selectOnly()
      ..addColumns([_db.localAssetEntity.id])
      ..where(_db.localAssetEntity.checksum.isNull() & _db.localAssetEntity.name.equals(name));
    return query.map((row) => row.read(_db.localAssetEntity.id)!).get();
  }

  Future<int> getHashedCount() {
    return _db.managers.localAssetEntity.filter((e) => e.checksum.isNull().not()).count();
  }

  Future<List<LocalAlbum>> getSourceAlbums(String localAssetId, {BackupSelection? backupSelection}) {
    final query = _db.localAlbumEntity.select()
      ..where(
        (lae) => existsQuery(
          _db.localAlbumAssetEntity.selectOnly()
            ..addColumns([_db.localAlbumAssetEntity.albumId])
            ..where(
              _db.localAlbumAssetEntity.albumId.equalsExp(lae.id) &
                  _db.localAlbumAssetEntity.assetId.equals(localAssetId),
            ),
        ),
      )
      ..orderBy([(lae) => OrderingTerm.asc(lae.name)]);
    if (backupSelection != null) {
      query.where((lae) => lae.backupSelection.equalsValue(backupSelection));
    }
    return query.map((localAlbum) => localAlbum.toDto()).get();
  }

  Future<Map<String, List<LocalAsset>>> getAssetsFromBackupAlbums(Iterable<String> remoteIds) async {
    if (remoteIds.isEmpty) {
      return {};
    }

    final result = <String, List<LocalAsset>>{};

    for (final slice in remoteIds.toSet().slices(kDriftMaxChunk)) {
      final rows =
          await (_db.select(_db.localAlbumAssetEntity).join([
                innerJoin(
                  _db.localAlbumEntity,
                  _db.localAlbumAssetEntity.albumId.equalsExp(_db.localAlbumEntity.id),
                  useColumns: false,
                ),
                innerJoin(_db.localAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id)),
                innerJoin(
                  _db.remoteAssetEntity,
                  _db.localAssetEntity.checksum.equalsExp(_db.remoteAssetEntity.checksum),
                  useColumns: false,
                ),
              ])..where(
                _db.localAlbumEntity.backupSelection.equalsValue(BackupSelection.selected) &
                    _db.remoteAssetEntity.id.isIn(slice),
              ))
              .get();

      for (final row in rows) {
        final albumId = row.readTable(_db.localAlbumAssetEntity).albumId;
        final asset = row.readTable(_db.localAssetEntity).toDto();
        (result[albumId] ??= <LocalAsset>[]).add(asset);
      }
    }

    return result;
  }

  /// Local asset → the item in the library (not in the trash) with the same content
  Future<Map<String, String>> getRemoteIds(Iterable<String> localIds) async {
    final found = <String, String>{};
    for (final slice in localIds.slices(kDriftMaxChunk)) {
      final query =
          _db.localAssetEntity.selectOnly().join([
              innerJoin(
                _db.remoteAssetEntity,
                _db.localAssetEntity.checksum.equalsExp(_db.remoteAssetEntity.checksum) &
                    _db.remoteAssetEntity.deletedAt.isNull(),
                useColumns: false,
              ),
            ])
            ..addColumns([_db.localAssetEntity.id, _db.remoteAssetEntity.id])
            ..where(_db.localAssetEntity.id.isIn(slice));
      for (final row in await query.get()) {
        found[row.read(_db.localAssetEntity.id)!] = row.read(_db.remoteAssetEntity.id)!;
      }
    }
    return found;
  }

  /// The favorites of the gallery, and besides them the photos with these [ids] or [checksums]; only those whose content
  /// was read
  Future<List<LocalAsset>> getForHearts({required List<String> ids, required List<String> checksums}) async {
    final found = <String, LocalAsset>{};
    Future<void> add(Expression<bool> Function($LocalAssetEntityTable row) which) async {
      final query = _db.localAssetEntity.select()..where((row) => row.checksum.isNotNull() & which(row));
      for (final row in await query.get()) {
        found[row.id] = row.toDto();
      }
    }

    await add((row) => row.isFavorite.equals(true));
    for (final slice in ids.slices(kDriftMaxChunk)) {
      await add((row) => row.id.isIn(slice));
    }
    for (final slice in checksums.slices(kDriftMaxChunk)) {
      await add((row) => row.checksum.isIn(slice));
    }
    return found.values.toList();
  }

  Future<void> setFavorite(Iterable<String> localIds, {required bool isFavorite}) => _db.batch((batch) {
    for (final id in localIds) {
      batch.update(
        _db.localAssetEntity,
        LocalAssetEntityCompanion(isFavorite: Value(isFavorite)),
        where: (row) => row.id.equals(id),
      );
    }
  });

  /// Those of [localIds] that are favorites in the gallery
  Future<Set<String>> getFavorites(Iterable<String> localIds) async {
    final wanted = localIds.toSet();
    final query = _db.localAssetEntity.selectOnly()
      ..addColumns([_db.localAssetEntity.id])
      ..where(_db.localAssetEntity.isFavorite.equals(true));
    final favorites = await query.map((row) => row.read(_db.localAssetEntity.id)!).get();
    return favorites.where(wanted.contains).toSet();
  }

  /// Those of [localIds] whose photo is in the locked folder
  Future<Set<String>> getHidden(Iterable<String> localIds) async {
    final hidden = _db.hiddenLocalAsset;
    final found = <String>{};
    for (final slice in localIds.slices(kDriftMaxChunk)) {
      final query = hidden.selectOnly()
        ..addColumns([hidden.assetId])
        ..where(hidden.assetId.isIn(slice));
      found.addAll(await query.map((row) => row.read(hidden.assetId)!).get());
    }
    return found;
  }

  /// These items were deleted in this app, together with their files: one that comes out of the phone's trash again later
  /// is wanted, and is backed up like a new one.
  Future<void> forgetBackups(Iterable<String> remoteIds) async {
    final (backedUp, local) = (_db.backedUpAssetEntity, _db.localAssetEntity);
    for (final slice in remoteIds.slices(kDriftMaxChunk)) {
      final query = backedUp.delete()
        ..where(
          (row) =>
              row.remoteId.isIn(slice) &
              notExistsQuery(
                local.selectOnly()
                  ..addColumns([local.id])
                  ..where(local.checksum.equalsExp(row.checksum)),
              ),
        );
      await query.go();
    }
  }

  /// Hides photos that Drime does not have yet, by their content.
  Future<void> hideHere(Iterable<String> checksums) => _db.batch(
    (batch) => batch.insertAll(_db.hiddenHereEntity, [
      for (final checksum in checksums) HiddenHereEntityCompanion.insert(checksum: checksum),
    ], mode: InsertMode.insertOrIgnore),
  );

  Future<void> showHere(Iterable<String> checksums) async {
    for (final slice in checksums.slices(kDriftMaxChunk)) {
      await (_db.hiddenHereEntity.delete()..where((row) => row.checksum.isIn(slice))).go();
    }
  }

  /// Files whose photo is in the locked folder → its item in Drime, null while it has none. What was deleted there is not
  /// among them.
  Future<Map<String, String?>> getHiddenFiles() async {
    final (hidden, here, local) = (_db.hiddenLocalAsset, _db.hiddenHereEntity, _db.localAssetEntity);
    // From the moment Drime has it, only what it says counts.
    final remote = _db.remoteAssetEntity;
    await (here.delete()..where(
          (row) => existsQuery(
            remote.selectOnly()
              ..addColumns([remote.id])
              ..where(remote.checksum.equalsExp(row.checksum)),
          ),
        ))
        .go();
    final query = hidden.selectOnly()..addColumns([hidden.assetId]);
    final onlyHere = local.selectOnly().join([
      innerJoin(here, here.checksum.equalsExp(local.checksum), useColumns: false),
    ])..addColumns([local.id]);
    return {
      for (final id in await onlyHere.map((row) => row.read(local.id)!).get()) id: null,
      ...await getRemoteIds(await query.map((row) => row.read(hidden.assetId)!).get()),
    };
  }

  /// Files whose content was not read yet, as large as one of these items in Drime, or with null as one in the locked
  /// folder: each may be that photo. The backup reads the folders that are ticked only.
  Future<List<String>> getUnreadLike(Iterable<String>? remoteIds) async {
    final (local, remote, exif) = (_db.localAssetEntity, _db.remoteAssetEntity, _db.remoteExifEntity);
    final found = <String>{};
    for (final slice in remoteIds?.slices(kDriftMaxChunk) ?? const [<String>[]]) {
      final sizes = exif.selectOnly()
        ..addColumns([exif.fileSize])
        ..join([innerJoin(remote, remote.id.equalsExp(exif.assetId), useColumns: false)])
        ..where(
          exif.fileSize.isBiggerThanValue(0) &
              (remoteIds == null
                  ? remote.visibility.equalsValue(AssetVisibility.locked) & remote.deletedAt.isNull()
                  : remote.id.isIn(slice)),
        );
      final query = local.selectOnly()
        ..addColumns([local.id])
        ..where(
          local.checksum.isNull() &
              // (one without a size is not shown either while something is hidden)
              (remoteIds == null
                  ? local.size.isInQuery(sizes) | local.size.isNull() & existsQuery(sizes)
                  : local.size.isInQuery(sizes)),
        );
      found.addAll(await query.map((row) => row.read(local.id)!).get());
    }
    return found.toList();
  }

  /// Photos whose content was not read yet, with another file of the same size on this phone; with [of] one of these
  Future<List<String>> getUnreadTwins({Iterable<String>? of}) async {
    if (of != null) {
      return {for (final slice in of.slices(kDriftMaxChunk)) ...await _getUnreadTwins((id) => id.isIn(slice))}.toList();
    }
    return _getUnreadTwins((_) => const Constant(true));
  }

  Future<List<String>> _getUnreadTwins(Expression<bool> Function(Expression<String> id) isOther) {
    final local = _db.localAssetEntity;
    final other = _db.alias(local, 'other');
    final query = local.selectOnly()
      ..addColumns([local.id])
      ..where(
        local.checksum.isNull() &
            local.size.isBiggerThanValue(0) &
            existsQuery(
              other.selectOnly()
                ..addColumns([other.id])
                ..where(other.size.equalsExp(local.size) & other.id.equalsExp(local.id).not() & isOther(other.id)),
            ),
      );
    return query.map((row) => row.read(local.id)!).get();
  }

  /// Which of [checksums] Drime has
  Future<Set<String>> getInDrime(Iterable<String> checksums) async {
    final found = <String>{};
    final remote = _db.remoteAssetEntity;
    for (final slice in checksums.slices(kDriftMaxChunk)) {
      final query = remote.selectOnly()
        ..addColumns([remote.checksum])
        ..where(remote.checksum.isIn(slice) & remote.deletedAt.isNull());
      found.addAll(await query.map((row) => row.read(remote.checksum)!).get());
    }
    return found;
  }

  /// Files of this phone with the same content, by it, each with the folders it is in and whether those are backed up. What
  /// is hidden stays out.
  Future<List<List<PhoneCopy>>> getCopies() async {
    final local = _db.localAssetEntity;
    final other = _db.alias(local, 'other');
    final isInBackup = _db.backupRepository.isInBackup;
    final query =
        local.select().join([
            leftOuterJoin(_db.localAlbumAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(local.id)),
            leftOuterJoin(_db.localAlbumEntity, _db.localAlbumEntity.id.equalsExp(_db.localAlbumAssetEntity.albumId)),
          ])
          ..where(
            local.checksum.isNotNull() &
                existsQuery(
                  other.selectOnly()
                    ..addColumns([other.id])
                    ..where(other.checksum.equalsExp(local.checksum) & other.id.equalsExp(local.id).not()),
                ) &
                notExistsQuery(
                  _db.remoteAssetEntity.selectOnly()
                    ..addColumns([_db.remoteAssetEntity.id])
                    ..where(
                      _db.remoteAssetEntity.checksum.equalsExp(local.checksum) &
                          _db.remoteAssetEntity.visibility.isInValues([AssetVisibility.locked, AssetVisibility.hidden]),
                    ),
                ) &
                local.checksum.isNotInQuery(
                  _db.hiddenHereEntity.selectOnly()..addColumns([_db.hiddenHereEntity.checksum]),
                ),
          )
          ..addColumns([isInBackup])
          ..orderBy([OrderingTerm.desc(local.createdAt), OrderingTerm.asc(local.id)]);
    final backedUp = <String>{};
    final groups = <String, Map<String, LocalAsset>>{};
    final folders = <String, List<LocalAlbumEntityData>>{};
    for (final row in await query.get()) {
      final asset = row.readTable(local).toDto();
      (groups[asset.checksum!] ??= {})[asset.id] = asset;
      if (row.read(isInBackup) ?? false) {
        backedUp.add(asset.id);
      }
      final folder = row.readTableOrNull(_db.localAlbumEntity);
      if (folder != null) {
        (folders[asset.id] ??= []).add(folder);
      }
    }
    return [
      for (final group in groups.values)
        [
          for (final asset in group.values)
            (
              asset: asset,
              folders: [for (final folder in folders[asset.id] ?? const <LocalAlbumEntityData>[]) folder.name],
              isBackedUp: backedUp.contains(asset.id),
            ),
        ],
    ];
  }

  Future<RemovalCandidatesResult> getRemovalCandidates(
    String userId,
    DateTime cutoffDate, {
    AssetKeepType keepMediaType = AssetKeepType.none,
    bool keepFavorites = true,
    Set<String> keepAlbumIds = const {},
  }) async {
    final iosSharedAlbumAssets = _db.localAlbumAssetEntity.selectOnly()
      ..addColumns([_db.localAlbumAssetEntity.assetId])
      ..join([
        innerJoin(
          _db.localAlbumEntity,
          _db.localAlbumAssetEntity.albumId.equalsExp(_db.localAlbumEntity.id),
          useColumns: false,
        ),
      ])
      ..where(_db.localAlbumEntity.isIosSharedAlbum.equals(true));

    final query = _db.localAssetEntity.select().join([
      innerJoin(_db.remoteAssetEntity, _db.localAssetEntity.checksum.equalsExp(_db.remoteAssetEntity.checksum)),
      leftOuterJoin(_db.remoteExifEntity, _db.remoteAssetEntity.id.equalsExp(_db.remoteExifEntity.assetId)),
    ]);

    Expression<bool> whereClause =
        _db.localAssetEntity.createdAt.isSmallerOrEqualValue(cutoffDate) &
        _db.remoteAssetEntity.ownerId.equals(userId) &
        _db.remoteAssetEntity.deletedAt.isNull() &
        // these leave through Hide, without a small copy, and are not shown outside of the locked folder
        _db.localAssetEntity.id.isNotInQuery(
          _db.hiddenLocalAsset.selectOnly()..addColumns([_db.hiddenLocalAsset.assetId]),
        );

    // Exclude assets that are in iOS shared albums
    whereClause = whereClause & _db.localAssetEntity.id.isNotInQuery(iosSharedAlbumAssets);

    if (keepAlbumIds.isNotEmpty) {
      final keepAlbumAssets = _db.localAlbumAssetEntity.selectOnly()
        ..addColumns([_db.localAlbumAssetEntity.assetId])
        ..where(_db.localAlbumAssetEntity.albumId.isIn(keepAlbumIds));
      whereClause = whereClause & _db.localAssetEntity.id.isNotInQuery(keepAlbumAssets);
    }

    if (keepMediaType == AssetKeepType.photosOnly) {
      // Keep photos = delete only videos
      whereClause = whereClause & _db.localAssetEntity.type.equalsValue(AssetType.video);
    } else if (keepMediaType == AssetKeepType.videosOnly) {
      // Keep videos = delete only photos
      whereClause = whereClause & _db.localAssetEntity.type.equalsValue(AssetType.image);
    }

    if (keepFavorites) {
      whereClause =
          whereClause & _db.localAssetEntity.isFavorite.equals(false) & _db.remoteAssetEntity.isFavorite.equals(false);
    }

    // what came back from Drime, or was changed since, just now
    final (kept, local) = (_db.keptAssetEntity, _db.localAssetEntity);
    final since = DateTime.now().subtract(FreedAssetRepository.rest);
    whereClause =
        whereClause &
        notExistsQuery(
          kept.selectOnly()
            ..addColumns([kept.checksum])
            ..where(
              kept.accountId.equals(userId) &
                  (kept.checksum.equalsExp(local.checksum) | kept.checksum.equalsExp(local.previousChecksum)) &
                  (kept.keptAt.isBiggerThanValue(since) | local.updatedAt.isBiggerThanValue(since)),
            ),
        );

    query.where(whereClause);

    final rows = await query.get();
    final assets = rows.map((row) => row.readTable(_db.localAssetEntity).toDto()).toList();
    final totalBytes = rows.fold<int>(0, (sum, row) {
      final fileSize = row.readTableOrNull(_db.remoteExifEntity)?.fileSize;
      return sum + (fileSize ?? 0);
    });

    return RemovalCandidatesResult(assets: assets, totalBytes: totalBytes);
  }

  Future<void> reconcileHashesFromCloudId() async {
    await _db.customUpdate(
      '''
      UPDATE local_asset_entity
      SET checksum = remote_asset_entity.checksum
      FROM remote_asset_cloud_id_entity
      INNER JOIN remote_asset_entity
        ON remote_asset_cloud_id_entity.asset_id = remote_asset_entity.id
      WHERE local_asset_entity.i_cloud_id = remote_asset_cloud_id_entity.cloud_id
        AND local_asset_entity.checksum IS NULL
        AND remote_asset_cloud_id_entity.adjustment_time IS local_asset_entity.adjustment_time
        AND remote_asset_cloud_id_entity.latitude IS local_asset_entity.latitude
        AND remote_asset_cloud_id_entity.longitude IS local_asset_entity.longitude
        AND remote_asset_cloud_id_entity.created_at IS local_asset_entity.created_at
      ''',
      updates: {_db.localAssetEntity},
      updateKind: UpdateKind.update,
    );
  }

  Future<String?> getPreviousRemoteId(String id) {
    final query = _db.selectOnly(_db.localAssetEntity)
      ..join([
        innerJoin(
          _db.remoteAssetEntity,
          _db.remoteAssetEntity.checksum.equalsExp(_db.localAssetEntity.previousChecksum),
        ),
        innerJoin(_db.authUserEntity, _db.authUserEntity.id.equalsExp(_db.remoteAssetEntity.ownerId)),
      ])
      ..addColumns([_db.remoteAssetEntity.id])
      ..where(_db.localAssetEntity.id.equals(id))
      ..limit(1);

    return query.map((row) => row.read(_db.remoteAssetEntity.id)).getSingleOrNull();
  }

  /// Whether another photo of this phone still is what this one was before it was edited
  Future<bool> isPreviousUsed(String id) async {
    final local = _db.localAssetEntity;
    final other = _db.alias(local, 'other');
    final query = local.selectOnly()
      ..addColumns([local.id])
      ..join([innerJoin(other, other.checksum.equalsExp(local.previousChecksum) & other.id.equalsExp(local.id).not())])
      ..where(local.id.equals(id))
      ..limit(1);
    return await query.getSingleOrNull() != null;
  }

  Future<void> updatePreviousChecksum(String id, String checksum) async {
    final query = _db.localAssetEntity.update()..where((row) => row.id.equals(id));
    await query.write(LocalAssetEntityCompanion(previousChecksum: Value(checksum)));
  }
}
