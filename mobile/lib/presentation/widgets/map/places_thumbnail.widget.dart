import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/providers/infrastructure/map.provider.dart';
import 'package:immich_mobile/widgets/map/map_thumbnail.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

/// A small map around the place with the most photos, or the world while no photo has a place
class PlacesThumbnail extends ConsumerWidget {
  final VoidCallback? onTap;

  const PlacesThumbnail({super.key, this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final start = ref.watch(mapStartProvider);
    if (!start.hasValue && !start.hasError) {
      return const SizedBox.shrink();
    }
    final centre = start.valueOrNull;
    return MapThumbnail(
      // (a map moves no more once it is made)
      key: ValueKey(centre),
      onTap: onTap == null ? null : (_, _) => onTap!(),
      zoom: centre == null ? 0 : 8,
      centre: centre ?? const LatLng(20, 0),
      showAttribution: false,
      themeMode: context.isDarkTheme ? ThemeMode.dark : ThemeMode.light,
    );
  }
}
