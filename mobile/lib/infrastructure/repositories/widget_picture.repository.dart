import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/query/timeline_exclusion_filter.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';

/// `localId`: the same picture on this phone, if it is there unchanged. `file`: a name that changes with the picture.
typedef WidgetPicture = ({String id, String? localId, int year, String file});

/// Which pictures the widgets on the Home Screen may show. Never hidden ones.
class WidgetPictureRepository {
  final Drift _db;

  const WidgetPictureRepository(this._db);

  Expression<bool> get _isShowable =>
      _db.remoteAssetEntity.deletedAt.isNull() &
      _db.remoteAssetEntity.type.equalsValue(AssetType.image) &
      (_db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.timeline) |
          _db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.archive));

  /// What the app picks by itself leaves out the archive and the albums that are excluded from All Photos.
  Expression<bool> get _isPickable =>
      _isShowable &
      _db.remoteAssetEntity.visibility.equalsValue(AssetVisibility.timeline) &
      _db.isRemoteAssetInTimeline(_db.remoteAssetEntity);

  Future<List<WidgetPicture>> _pick(Expression<bool> which, int count, {String? album}) async {
    final asset = _db.remoteAssetEntity;
    final local = _db.localAssetEntity;
    final link = _db.remoteAlbumAssetEntity;
    final query =
        _db.select(asset).join([
            leftOuterJoin(local, local.checksum.equalsExp(asset.checksum)),
            if (album != null) innerJoin(link, link.assetId.equalsExp(asset.id) & link.albumId.equals(album)),
          ])
          ..where(which)
          ..groupBy([asset.id])
          ..orderBy([OrderingTerm.random()])
          ..limit(count);
    return [
      for (final row in await query.get())
        if (row.readTable(asset) case final picture)
          (
            id: picture.id,
            localId: picture.isEdited ? null : row.readTableOrNull(local)?.id,
            file: '${picture.id}-${picture.updatedAt.millisecondsSinceEpoch}${picture.isEdited ? 'e' : ''}.jpg',
            year: (picture.localDateTime ?? picture.createdAt).year,
          ),
    ];
  }

  Future<List<WidgetPicture>> any(int count) => _pick(_isPickable, count);

  Future<List<WidgetPicture>> favorites(int count) =>
      _pick(_isShowable & _db.remoteAssetEntity.isFavorite.equals(true), count);

  Future<List<WidgetPicture>> ofAlbum(String album, int count) => _pick(_isShowable, count, album: album);

  /// Taken on this day of earlier years
  Future<List<WidgetPicture>> onThisDay(DateTime day, int count) {
    final date = '$day'.substring(0, 10);
    final taken = _db.remoteAssetEntity.groupDate;
    return _pick(_isPickable & taken.like('____${date.substring(4)}') & taken.isSmallerThanValue('${day.year}'), count);
  }

  Future<List<({String id, String name})>> albums() {
    final query = _db.select(_db.remoteAlbumEntity)..orderBy([(album) => OrderingTerm.asc(album.name.lower())]);
    return query.map((album) => (id: album.id, name: album.name)).get();
  }

  /// Which of [ids] may still be shown, and which of these also without having been asked for (see [_isPickable])
  Future<({Set<String> showable, Set<String> pickable})> check(Iterable<String> ids) async {
    Future<Set<String>> those(Expression<bool> which) async {
      final asset = _db.remoteAssetEntity;
      final query = _db.selectOnly(asset)
        ..addColumns([asset.id])
        ..where(asset.id.isIn(ids) & which);
      return (await query.map((row) => row.read(asset.id)!).get()).toSet();
    }

    return (showable: await those(_isShowable), pickable: await those(_isPickable));
  }
}
