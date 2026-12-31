import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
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
              .remote([me.id], TimelineMapOptions(bounds: bounds, albumId: albumId))
              .markerSource(bounds))
        marker.assetId,
    };
    expect(await shown(album.id), {mine, theirs});
    expect(await shown(null), {mine, outside});
  });
}
