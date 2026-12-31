import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../repository_context.dart';

void main() {
  test('an album on the map shows its photos only, whoever they belong to', () async {
    final ctx = MediumRepositoryContext();
    addTearDown(ctx.dispose);
    final me = await ctx.newUser();
    final other = await ctx.newUser();
    final album = await ctx.newRemoteAlbum(ownerId: me.id);
    Future<String> photo(String owner, double? latitude, {bool isIn = true, DateTime? deletedAt}) async {
      final asset = await ctx.newRemoteAsset(ownerId: owner, deletedAt: deletedAt);
      await ctx.db
          .into(ctx.db.remoteExifEntity)
          .insert(
            RemoteExifEntityCompanion.insert(assetId: asset.id, latitude: Value(latitude), longitude: Value(latitude)),
          );
      if (isIn) {
        await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: asset.id);
      }
      return asset.id;
    }

    final mine = await photo(me.id, 1);
    final theirs = await photo(other.id, 2);
    await photo(me.id, null);
    await photo(me.id, 3, deletedAt: DateTime.now());
    final outside = await photo(me.id, 4, isIn: false);

    final bounds = LatLngBounds(southwest: const LatLng(0, 0), northeast: const LatLng(9, 9));
    Future<Set<String>> shown(String? albumId) async => {
      for (final marker
          in await ctx.db.mapRepository
              .photos([me.id], TimelineMapOptions(bounds: bounds, albumId: albumId))
              .markerSource(bounds))
        marker.assetId,
    };
    expect(await shown(album.id), {mine, theirs});
    expect(await shown(null), {mine, outside});
  });

  test('no photo of a large library is missing on the map, and it opens where most of them are', () async {
    final ctx = MediumRepositoryContext();
    addTearDown(ctx.dispose);
    final me = await ctx.newUser();
    const count = 50000;
    await ctx.db.batch((batch) {
      batch.insertAll(ctx.db.remoteAssetEntity, [
        for (var i = 0; i < count; i++)
          RemoteAssetEntityCompanion.insert(
            id: '$i',
            name: '$i.jpg',
            type: AssetType.image,
            checksum: '$i',
            ownerId: me.id,
            visibility: AssetVisibility.timeline,
          ),
      ]);
      batch.insertAll(ctx.db.remoteExifEntity, [
        for (var i = 0; i < count; i++)
          RemoteExifEntityCompanion.insert(
            assetId: '$i',
            // one far away, a third in one town, the others all over the world
            latitude: Value(
              i == 0
                  ? -54.8
                  : i % 3 == 0
                  ? 48.2 + i / 1e7
                  : (i % 120) - 50.5,
            ),
            longitude: Value(
              i == 0
                  ? -68.3
                  : i % 3 == 0
                  ? 16.4
                  : (i % 337) - 160.5,
            ),
          ),
      ]);
    });
    final world = LatLngBounds(southwest: const LatLng(-85, -180), northeast: const LatLng(85, 180));
    final map = ctx.db.mapRepository.photos([me.id], TimelineMapOptions(bounds: world));
    final markers = await map.markerSource(world);
    expect(markers.fold(0, (sum, marker) => sum + marker.count), count);
    expect(markers.length, lessThan(17000));
    expect(
      markers.where((marker) => (marker.location.latitude + 54.8).abs() < 1.5 && marker.location.longitude < -67),
      isNotEmpty,
    );
    final start = (await map.start())!;
    expect(start.latitude, closeTo(48.2, 0.1));
    expect(start.longitude, closeTo(16.4, 0.1));
  });
}
