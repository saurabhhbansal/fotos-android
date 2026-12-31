import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/infrastructure/repositories/map.repository.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

typedef MapMarkerSource = Future<List<Marker>> Function(LatLngBounds? bounds);

/// `start`: where most of the photos are, null when none has a place
typedef MapQuery = ({MapMarkerSource markerSource, Future<LatLng?> Function() start});

class MapFactory {
  final MapRepository _mapRepository;

  const MapFactory({required this._mapRepository});

  MapService photos(List<String> ownerIds, TimelineMapOptions options) =>
      MapService(_mapRepository.photos(ownerIds, options));
}

class MapService {
  final MapQuery _query;

  const MapService(this._query);

  Future<List<Marker>> Function(LatLngBounds? bounds) get getMarkers => _query.markerSource;

  Future<LatLng?> getStart() => _query.start();
}
