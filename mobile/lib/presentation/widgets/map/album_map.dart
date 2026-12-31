import 'dart:math';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/map/map.state.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

/// The smallest part of the map that has all of these on it. Null without any.
LatLngBounds? boundsOf(Iterable<LatLng> places) {
  if (places.isEmpty) {
    return null;
  }
  final lats = places.map((place) => place.latitude);
  final lngs = places.map((place) => place.longitude);
  return LatLngBounds(
    southwest: LatLng(lats.reduce(min), lngs.reduce(min)),
    northeast: LatLng(lats.reduce(max), lngs.reduce(max)),
  );
}

/// The map with only the photos of [album]
Future<void> showAlbumOnMap(BuildContext context, WidgetRef ref, RemoteAlbum album) async {
  final markers = await ref
      .read(driftProvider)
      .mapRepository
      .photos(
        const [],
        TimelineMapOptions(
          bounds: LatLngBounds(southwest: const LatLng(0, 0), northeast: const LatLng(0, 0)),
          albumId: album.id,
        ),
      )
      .markerSource(null);
  if (!context.mounted) {
    return;
  }
  final bounds = boundsOf(markers.map((marker) => marker.location));
  if (bounds == null) {
    ImmichToast.show(context: context, msg: context.t.album_no_places);
    return;
  }
  final map = ref.read(mapStateProvider.notifier);
  final before = map.showAlbum(album.id);
  try {
    await context.pushRoute(MapRoute(initialBounds: bounds));
  } finally {
    map.showAlbum(before);
  }
}
