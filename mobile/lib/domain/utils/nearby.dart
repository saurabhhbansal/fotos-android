import 'dart:math';

import 'package:maplibre_gl/maplibre_gl.dart';

/// How far "nearby" reaches, as on the iPhone
const nearbyMetres = 1000;

/// A square around [latitude]/[longitude] that reaches [nearbyMetres] to every side
LatLngBounds nearbyBounds(double latitude, double longitude) {
  // (a degree of latitude; one of longitude shrinks towards the poles)
  const metresPerDegree = 111320;
  const tall = nearbyMetres / metresPerDegree;
  final wide = tall / max(cos(latitude * pi / 180), 0.001);
  // (past the date line a longitude goes on at the other side)
  double around(double value) => wide >= 180 ? value.sign * 180 : (value + 180) % 360 - 180;
  return LatLngBounds(
    southwest: LatLng(max(latitude - tall, -90), around(wide >= 180 ? -180 : longitude - wide)),
    northeast: LatLng(min(latitude + tall, 90), around(wide >= 180 ? 180 : longitude + wide)),
  );
}
