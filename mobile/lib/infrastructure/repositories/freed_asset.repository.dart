import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/freed_asset.dart';
import 'package:immich_mobile/data/db/main/table/local/freed_asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/kept_asset.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.drift.dart';

/// The record of what left this phone because Drime has it, and of what came back from there, for the account that is
/// signed in.
@DriftAccessor()
class FreedAssetRepository extends DatabaseAccessor<Drift> with $FreedAssetRepositoryMixin {
  FreedAssetRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  /// The start of the IDs of pictures of an edit that are kept beside an original which is on the phone
  static const editPrefix = 'edit:';

  /// The start of the IDs of small copies that were found without a record of what left
  static const copyPrefix = 'copy:';

  /// How long Free Up Space leaves alone what came back from Drime, or was changed since (`SaveToDevice.rest`)
  static const rest = Duration(days: 7);

  Future<String?> get _account async => (await (_db.authUserEntity.select()..limit(1)).getSingleOrNull())?.id;

  Expression<bool> _isMine(Expression<String> account) => account.isInQuery(
    _db.selectOnly(_db.authUserEntity)
      ..addColumns([_db.authUserEntity.id])
      ..limit(1),
  );

  /// What [add] keeps of these files. Asked while they are still here. [remoteIds]: file of this phone → item in Drime
  Future<List<FreedAsset>> describe(Map<String, String> remoteIds) async {
    final now = DateTime.now();
    final (local, albums, inAlbum) = (_db.localAssetEntity, _db.localAlbumEntity, _db.localAlbumAssetEntity);
    final found = <String, FreedAsset>{};
    for (final slice in remoteIds.keys.slices(kDriftMaxChunk)) {
      final query =
          local.select().join([
              leftOuterJoin(inAlbum, inAlbum.assetId.equalsExp(local.id), useColumns: false),
              leftOuterJoin(albums, albums.id.equalsExp(inAlbum.albumId)),
            ])
            ..where(local.id.isIn(slice) & local.checksum.isNotNull())
            ..orderBy([OrderingTerm.asc(albums.id)]);
      for (final row in await query.get()) {
        final asset = row.readTable(local);
        final album = row.readTableOrNull(albums);
        found[asset.id] ??= FreedAsset(
          id: asset.id,
          remoteId: remoteIds[asset.id]!,
          checksum: asset.checksum!,
          name: asset.name,
          albumId: album?.id,
          albumName: album?.name,
          takenAt: asset.createdAt,
          freedAt: now,
        );
      }
    }
    return found.values.toList();
  }

  /// [hidden]: Hide takes them.
  Future<void> add(Iterable<FreedAsset> assets, {HiddenForm? hidden}) async {
    final account = assets.isEmpty ? null : await _account;
    if (account == null) {
      return;
    }
    await _insert(account, assets, hidden: hidden, mode: InsertMode.insertOrReplace);
  }

  /// Notes photos that are about to leave, so that they are known even if the app ends before [add]. A record there is
  /// stays as it is. Returns the IDs of those that had none, for [remove] if they don't leave after all.
  Future<Set<String>> addAhead(Iterable<FreedAsset> assets, {HiddenForm? hidden}) async {
    final account = assets.isEmpty ? null : await _account;
    if (account == null) {
      return const {};
    }
    final known = <String>{};
    for (final slice in assets.map((asset) => asset.id).slices(kDriftMaxChunk)) {
      final query = _db.freedAssetEntity.select()..where((row) => row.accountId.equals(account) & row.id.isIn(slice));
      known.addAll(await query.map((row) => row.id).get());
    }
    final fresh = assets.where((asset) => !known.contains(asset.id)).toList();
    await _insert(account, fresh, hidden: hidden, mode: InsertMode.insertOrIgnore);
    return {for (final asset in fresh) asset.id};
  }

  Future<void> remove(Iterable<String> ids) async {
    for (final slice in ids.slices(kDriftMaxChunk)) {
      final query = _db.freedAssetEntity.delete()..where((row) => _isMine(row.accountId) & row.id.isIn(slice));
      await query.go();
    }
  }

  /// Forgets records of files that are still on this phone, or back in it, and have no small copy. [except]: those that are
  /// about to leave. Whoever is signed in: what is here did not leave.
  Future<void> dropStillHere({Set<String> except = const {}}) async {
    final (freed, local) = (_db.freedAssetEntity, _db.localAssetEntity);
    final query = freed.selectOnly(distinct: true)
      ..addColumns([freed.id])
      ..where(
        freed.copyId.isNull() &
            existsQuery(
              local.selectOnly()
                ..addColumns([local.id])
                ..where(local.id.equalsExp(freed.id)),
            ),
      );
    final here = (await query.map((row) => row.read(freed.id)!).get()).toSet().difference(except);
    for (final slice in here.slices(kDriftMaxChunk)) {
      await (freed.delete()..where((row) => row.copyId.isNull() & row.id.isIn(slice))).go();
    }
  }

  Future<void> _insert(String account, Iterable<FreedAsset> assets, {HiddenForm? hidden, required InsertMode mode}) =>
      _db.batch((batch) {
        batch.insertAll(_db.freedAssetEntity, [
          for (final asset in assets)
            FreedAssetEntityCompanion.insert(
              accountId: account,
              id: asset.id,
              remoteId: asset.remoteId,
              checksum: asset.checksum,
              name: asset.name,
              albumId: Value(asset.albumId),
              albumName: Value(asset.albumName),
              takenAt: asset.takenAt,
              freedAt: Value(asset.freedAt),
              copyId: Value(asset.copyId),
              copySize: Value(asset.copySize),
              hidden: Value(hidden ?? asset.hidden),
              copyDue: Value(asset.copyDue),
            ),
        ], mode: mode);
      });

  /// The items in Drime whose original Free Up Space or Hide took off this phone
  Future<Set<String>> getOriginalsTaken() async {
    final freed = _db.freedAssetEntity;
    final query = freed.selectOnly(distinct: true)
      ..addColumns([freed.remoteId])
      ..where(_isMine(freed.accountId) & freed.id.like('$editPrefix%').not());
    return (await query.map((row) => row.read(freed.remoteId)!).get()).toSet();
  }

  /// How many originals this app took off the phone are not back on it: they are only in Drime now.
  Future<int> countAway() async {
    final (freed, local) = (_db.freedAssetEntity, _db.localAssetEntity);
    final count = freed.checksum.count(distinct: true);
    final query = freed.selectOnly()
      ..addColumns([count])
      ..where(
        _isMine(freed.accountId) &
            freed.id.like('$editPrefix%').not() &
            notExistsQuery(
              local.selectOnly()
                ..addColumns([local.id])
                ..where(local.checksum.equalsExp(freed.checksum)),
            ),
      );
    return await query.map((row) => row.read(count)!).getSingle();
  }

  /// Photos that left without the small copy that was to take their place, whose original is not back, and that are still
  /// to be seen in Drime
  Future<List<FreedAsset>> getCopyDue() {
    final (freed, local, remote) = (_db.freedAssetEntity, _db.localAssetEntity, _db.remoteAssetEntity);
    final query = freed.select().join([innerJoin(remote, remote.id.equalsExp(freed.remoteId), useColumns: false)])
      ..where(
        _isMine(freed.accountId) &
            freed.copyDue.equals(true) &
            freed.copyId.isNull() &
            freed.hidden.isNull() &
            remote.visibility.equalsValue(AssetVisibility.locked).not() &
            remote.deletedAt.isNull() &
            notExistsQuery(
              local.selectOnly()
                ..addColumns([local.id])
                ..where(local.checksum.equalsExp(freed.checksum)),
            ),
      )
      ..orderBy([OrderingTerm.asc(freed.takenAt)]);
    return query.map((row) => row.readTable(freed).toDto()).get();
  }

  /// These contents came back from Drime onto the phone.
  Future<void> addKept(Iterable<String> checksums, {DateTime? at}) async {
    final account = checksums.isEmpty ? null : await _account;
    if (account == null) {
      return;
    }
    await _db.batch((batch) {
      batch.insertAll(_db.keptAssetEntity, [
        for (final checksum in checksums)
          KeptAssetEntityCompanion.insert(accountId: account, checksum: checksum, keptAt: at ?? DateTime.now()),
      ], mode: InsertMode.insertOrReplace);
    });
  }

  /// The items in Drime of everything that left this phone
  Future<Set<String>> getRemoteIds() async {
    final freed = _db.freedAssetEntity;
    final query = freed.selectOnly(distinct: true)
      ..addColumns([freed.remoteId])
      ..where(_isMine(freed.accountId));
    return (await query.map((row) => row.read(freed.remoteId)!).get()).toSet();
  }

  Future<void> setCopy(String id, ({String id, int size}) copy) async {
    final query = _db.freedAssetEntity.update()..where((row) => _isMine(row.accountId) & row.id.equals(id));
    await query.write(
      FreedAssetEntityCompanion(copyId: Value(copy.id), copySize: Value(copy.size), copyDue: const Value(false)),
    );
  }

  /// Those of these items in Drime
  Future<List<FreedAsset>> get(Iterable<String> remoteIds) async {
    final found = <FreedAsset>[];
    for (final slice in remoteIds.toSet().slices(kDriftMaxChunk)) {
      final query = _db.freedAssetEntity.select()
        ..where((row) => _isMine(row.accountId) & row.remoteId.isIn(slice))
        ..orderBy([(row) => OrderingTerm.asc(row.id)]);
      found.addAll(await query.map((row) => row.toDto()).get());
    }
    return found;
  }

  /// Hide takes the small copies of these items off the phone.
  Future<void> setHidden(Iterable<String> remoteIds, HiddenForm form) async {
    for (final slice in remoteIds.slices(kDriftMaxChunk)) {
      final query = _db.freedAssetEntity.update()
        ..where((row) => _isMine(row.accountId) & row.remoteId.isIn(slice) & row.hidden.isNull());
      await query.write(FreedAssetEntityCompanion(hidden: Value(form)));
    }
  }

  /// What Hide took off this phone, of photos that are shown again since
  Future<List<FreedAsset>> getUnhidden() {
    final (freed, remote) = (_db.freedAssetEntity, _db.remoteAssetEntity);
    final query = freed.select().join([innerJoin(remote, remote.id.equalsExp(freed.remoteId), useColumns: false)])
      ..where(
        _isMine(freed.accountId) &
            freed.hidden.isNotNull() &
            remote.visibility.equalsValue(AssetVisibility.locked).not() &
            remote.deletedAt.isNull(),
      )
      // (an original that left comes back before the picture of an edit that stood beside it)
      ..orderBy([OrderingTerm.asc(freed.id.like('$editPrefix%')), OrderingTerm.asc(freed.takenAt)]);
    return query.map((row) => row.readTable(freed).toDto()).get();
  }

  /// The small copies of this item are back.
  Future<void> endHidden(String remoteId) async {
    final query = _db.freedAssetEntity.update()..where((row) => _isMine(row.accountId) & row.remoteId.equals(remoteId));
    await query.write(const FreedAssetEntityCompanion(hidden: Value(null)));
  }

  /// The small copy of each item in Drime that has one on this phone, by the ID in the phone's photos. Not of hidden ones.
  Stream<Map<String, String>> watchCopies() {
    final freed = _db.freedAssetEntity;
    final query = freed.selectOnly()
      ..addColumns([freed.remoteId, freed.copyId])
      ..where(_isMine(freed.accountId) & freed.copyId.isNotNull() & freed.hidden.isNull());
    return query
        .map((row) => MapEntry(row.read(freed.remoteId)!, row.read(freed.copyId)!))
        .watch()
        .map(Map.fromEntries);
  }

  /// The small copies that belong to a photo, whoever is signed in
  Future<Set<String>> getCopyIds() async {
    final copyId = _db.freedAssetEntity.copyId;
    final query = _db.freedAssetEntity.selectOnly()
      ..addColumns([copyId])
      ..where(copyId.isNotNull());
    return (await query.map((row) => row.read(copyId)!).get()).toSet();
  }

  /// The small copies of these items, as far as neither the phone nor Drime has a file with the content of the original.
  /// Not of hidden ones.
  Future<List<String>> getAlone(Iterable<String> remoteIds) async {
    final (freed, local, remote, here) = (
      _db.freedAssetEntity,
      _db.localAssetEntity,
      _db.remoteAssetEntity,
      _db.hiddenHereEntity,
    );
    final found = <String>[];
    for (final slice in remoteIds.slices(kDriftMaxChunk)) {
      final query = freed.selectOnly(distinct: true)
        ..addColumns([freed.copyId])
        ..where(
          _isMine(freed.accountId) &
              freed.remoteId.isIn(slice) &
              freed.copyId.isNotNull() &
              freed.hidden.isNull() &
              notExistsQuery(
                local.selectOnly()
                  ..addColumns([local.id])
                  ..where(local.checksum.equalsExp(freed.checksum)),
              ) &
              notExistsQuery(
                remote.selectOnly()
                  ..addColumns([remote.id])
                  ..where(remote.checksum.equalsExp(freed.checksum)),
              ) &
              notExistsQuery(
                here.selectOnly()
                  ..addColumns([here.checksum])
                  ..where(here.checksum.equalsExp(freed.checksum)),
              ),
        );
      found.addAll(await query.map((row) => row.read(freed.copyId)!).get());
    }
    return found;
  }

  /// These small copies are gone, or no longer copies.
  Future<void> forgetCopies(Iterable<String> copyIds) async {
    for (final slice in copyIds.slices(kDriftMaxChunk)) {
      final query = _db.freedAssetEntity.update()..where((row) => row.copyId.isIn(slice));
      await query.write(const FreedAssetEntityCompanion(copyId: Value(null), copySize: Value(null)));
    }
  }

  /// These are on the phone again. The record of one whose small copy could not be removed stays.
  Future<void> forget(Iterable<String> remoteIds) async {
    for (final slice in remoteIds.slices(kDriftMaxChunk)) {
      final query = _db.freedAssetEntity.delete()
        ..where((row) => _isMine(row.accountId) & row.remoteId.isIn(slice) & row.copyId.isNull());
      await query.go();
    }
  }

  /// Freed ones with a small copy whose original is on this phone again, for example out of the phone's trash
  Future<List<String>> getReturned() {
    final (freed, local) = (_db.freedAssetEntity, _db.localAssetEntity);
    final query = freed.selectOnly(distinct: true)
      ..addColumns([freed.remoteId])
      ..where(
        _isMine(freed.accountId) &
            freed.copyId.isNotNull() &
            freed.id.like('$editPrefix%').not() &
            existsQuery(
              local.selectOnly()
                ..addColumns([local.id])
                ..where(local.checksum.equalsExp(freed.checksum)),
            ),
      );
    return query.map((row) => row.read(freed.remoteId)!).get();
  }

  /// Items in the locked folder with a small copy on this phone
  Future<List<String>> getHidden() {
    final (freed, remote) = (_db.freedAssetEntity, _db.remoteAssetEntity);
    final query =
        freed.selectOnly(distinct: true).join([
            innerJoin(remote, remote.id.equalsExp(freed.remoteId), useColumns: false),
          ])
          ..addColumns([freed.remoteId])
          ..where(
            _isMine(freed.accountId) &
                freed.copyId.isNotNull() &
                remote.visibility.equalsValue(AssetVisibility.locked) &
                remote.deletedAt.isNull(),
          );
    return query.map((row) => row.read(freed.remoteId)!).get();
  }

  /// Those of these items in Drime that were edited in the app
  Future<Set<String>> getEdited(Iterable<String> remoteIds) async {
    final remote = _db.remoteAssetEntity;
    final found = <String>{};
    for (final slice in remoteIds.toSet().slices(kDriftMaxChunk)) {
      final query = remote.selectOnly()
        ..addColumns([remote.id])
        ..where(remote.id.isIn(slice) & remote.isEdited.equals(true));
      found.addAll(await query.map((row) => row.read(remote.id)!).get());
    }
    return found;
  }

  /// Every picture of this account in Drime, to find out which one a small copy belongs to
  Future<List<({String id, String checksum, String name, DateTime taken, bool isTrashed})>> getPictures() {
    final remote = _db.remoteAssetEntity;
    final query = remote.selectOnly()
      ..addColumns([remote.id, remote.checksum, remote.name, remote.createdAt, remote.deletedAt])
      ..where(_isMine(remote.ownerId) & remote.type.equalsValue(AssetType.image));
    return query
        .map(
          (row) => (
            id: row.read(remote.id)!,
            checksum: row.read(remote.checksum)!,
            name: row.read(remote.name)!,
            taken: row.read(remote.createdAt)!,
            isTrashed: row.read(remote.deletedAt) != null,
          ),
        )
        .get();
  }
}
