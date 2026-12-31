import 'dart:math';

import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/domain/services/map.service.dart';
import 'package:immich_mobile/infrastructure/repositories/map.repository.drift.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

@DriftAccessor()
class MapRepository extends DatabaseAccessor<Drift> with $MapRepositoryMixin {
  MapRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  MapQuery photos(List<String> ownerIds, TimelineMapOptions options) =>
      (markerSource: (bounds) => _getMarkers(ownerIds, options, bounds), start: () => _getStart(ownerIds, options));

  /// How many squares a side of the visible part has: photos in the same one are one marker with their number. More could
  /// not be told apart, and the map takes any library that way.
  static const _squares = 128;

  Future<List<Marker>> _getMarkers(List<String> ownerIds, TimelineMapOptions options, LatLngBounds? bounds) async {
    final (tall, wide) = switch (bounds) {
      null => (180.0, 360.0),
      LatLngBounds(:final southwest, :final northeast) => (
        northeast.latitude - southwest.latitude,
        (northeast.longitude - southwest.longitude) % 360,
      ),
    };
    // (a map that shows the whole world has no width)
    final step = min(max(tall, wide == 0 ? 360.0 : wide), 180.0) / _squares;
    final squares = await _squaresOf(ownerIds, options, bounds, step);
    return [
      for (final square in squares)
        Marker(assetId: square.photo, location: LatLng(square.latitude, square.longitude), count: square.count),
    ];
  }

  /// The place with the most photos: the middle of those in one square degree. Null when no photo has a place.
  Future<LatLng?> _getStart(List<String> ownerIds, TimelineMapOptions options) async {
    final squares = await _squaresOf(ownerIds, options, null, 1);
    if (squares.isEmpty) {
      return null;
    }
    final most = squares.reduce((a, b) => b.count > a.count ? b : a);
    return LatLng(most.latitude, most.longitude);
  }

  Future<List<({String photo, double latitude, double longitude, int count})>> _squaresOf(
    List<String> ownerIds,
    TimelineMapOptions options,
    LatLngBounds? bounds,
    double step,
  ) async {
    final (asset, exif) = (_db.remoteAssetEntity, _db.remoteExifEntity);
    final (local, only, details) = (_db.localAssetEntity, _db.phoneOnlyAsset, _db.phoneDetailEntity);

    // (nothing on the earth is below zero that way, so cutting off is rounding down)
    Expression<int> square(Expression<double> latitude, Expression<double> longitude) =>
        ((latitude + const Constant(90)) / Constant(step)).cast<int>() * const Constant(1000000) +
        ((longitude + const Constant(180)) / Constant(step)).cast<int>();

    final (latitude, longitude, count) = (exif.latitude.avg(), exif.longitude.avg(), countAll());
    final inDrime = exif.selectOnly()
      ..addColumns([exif.assetId.min(), latitude, longitude, count])
      ..join([innerJoin(asset, asset.id.equalsExp(exif.assetId), useColumns: false)])
      ..where(_db.isRemoteOnMap(asset, ownerIds, options, bounds) & exif.hasPlace)
      ..groupBy([square(exif.latitude, exif.longitude)]);
    final found = await inDrime
        .map(
          (row) => (
            photo: row.read(exif.assetId.min())!,
            latitude: row.read(latitude)!,
            longitude: row.read(longitude)!,
            count: row.read(count)!,
          ),
        )
        .get();

    final (hereLatitude, hereLongitude) = (details.latitude.avg(), details.longitude.avg());
    final onPhone = local.selectOnly()
      ..addColumns([only.faceAssetId.min(), hereLatitude, hereLongitude, count])
      ..join([
        innerJoin(only, only.assetId.equalsExp(local.id), useColumns: false),
        innerJoin(details, details.checksum.equalsExp(local.checksum), useColumns: false),
      ])
      ..where(_db.isLocalOnMap(local, options, bounds))
      ..groupBy([square(details.latitude, details.longitude)]);
    final here = await onPhone
        .map(
          (row) => (
            photo: row.read(only.faceAssetId.min())!,
            latitude: row.read(hereLatitude)!,
            longitude: row.read(hereLongitude)!,
            count: row.read(count)!,
          ),
        )
        .get();
    if (here.isEmpty) {
      return found;
    }

    // those of both lists that are in the same square
    final together = <(int, int), ({String photo, double latitude, double longitude, int count})>{};
    for (final some in [...found, ...here]) {
      final key = ((some.latitude + 90) ~/ step, (some.longitude + 180) ~/ step);
      together[key] = switch (together[key]) {
        null => some,
        final other => (
          photo: other.photo,
          latitude: (other.latitude * other.count + some.latitude * some.count) / (other.count + some.count),
          longitude: (other.longitude * other.count + some.longitude * some.count) / (other.count + some.count),
          count: other.count + some.count,
        ),
      };
    }
    return together.values.toList();
  }
}

extension MapFilter on Drift {
  Expression<bool> isRemoteOnMap(
    $RemoteAssetEntityTable asset,
    List<String> ownerIds,
    TimelineMapOptions options,
    LatLngBounds? bounds,
  ) {
    final albumId = options.albumId;
    final inAlbums = remoteAlbumAssetEntity;
    return asset.deletedAt.isNull() &
        asset.visibility.equalsValue(AssetVisibility.timeline) &
        // the photos of an album, whoever they belong to
        (albumId == null
            ? asset.ownerId.isIn(ownerIds)
            : asset.id.isInQuery(
                inAlbums.selectOnly()
                  ..addColumns([inAlbums.assetId])
                  ..where(inAlbums.albumId.equals(albumId)),
              )) &
        asset.id.isInQuery(
          remoteExifEntity.selectOnly()
            ..addColumns([remoteExifEntity.assetId])
            ..where(bounds == null ? remoteExifEntity.hasPlace : remoteExifEntity.inBounds(bounds)),
        ) &
        (options.onlyFavorites ? asset.isFavorite.equals(true) : const Constant(true)) &
        _isInTime(asset.createdAt, options);
  }

  /// (goes with [PhoneOnlyAsset])
  Expression<bool> isLocalOnMap($LocalAssetEntityTable asset, TimelineMapOptions options, LatLngBounds? bounds) {
    final details = phoneDetailEntity;
    // (one that is not in Drime is in no album there)
    if (options.albumId != null) {
      return const Constant(false);
    }
    return asset.checksum.isInQuery(
          details.selectOnly()
            ..addColumns([details.checksum])
            ..where(
              bounds == null
                  ? _hasPlace(details.latitude, details.longitude)
                  : _isWithin(details.latitude, details.longitude, bounds),
            ),
        ) &
        (options.onlyFavorites ? asset.isFavorite.equals(true) : const Constant(true)) &
        _isInTime(asset.createdAt, options);
  }

  Expression<bool> _isInTime(Expression<DateTime> date, TimelineMapOptions options) {
    final (:from, :to) = (from: options.timeRange.from, to: options.timeRange.to);
    if (from != null || to != null) {
      return (from == null ? const Constant(true) : date.isBiggerOrEqualValue(from)) &
          (to == null ? const Constant(true) : date.isSmallerOrEqualValue(to));
    }
    return options.relativeDays > 0
        ? date.isBiggerOrEqualValue(DateTime.now().toUtc().subtract(Duration(days: options.relativeDays)))
        : const Constant(true);
  }
}

extension MapBounds on $RemoteExifEntityTable {
  Expression<bool> get hasPlace => _hasPlace(latitude, longitude);

  Expression<bool> inBounds(LatLngBounds bounds) => _isWithin(latitude, longitude, bounds);
}

Expression<bool> _hasPlace(Expression<double> latitude, Expression<double> longitude) =>
    latitude.isNotNull() & longitude.isNotNull();

Expression<bool> _isWithin(Expression<double> latitude, Expression<double> longitude, LatLngBounds bounds) {
  final LatLngBounds(:southwest, :northeast) = bounds;
  // (180 is the same as -180: the whole world)
  final isWithin = southwest.longitude == northeast.longitude
      ? const Constant(true)
      : southwest.longitude < northeast.longitude
      ? longitude.isBetweenValues(southwest.longitude, northeast.longitude)
      : (longitude.isBiggerOrEqualValue(southwest.longitude) | longitude.isSmallerOrEqualValue(northeast.longitude));
  return latitude.isBetweenValues(southwest.latitude, northeast.latitude) & isWithin;
}
