import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/map/map.widget.dart';
import 'package:immich_mobile/presentation/widgets/map/map_filter_chip.widget.dart';
import 'package:immich_mobile/presentation/widgets/map/map_settings_sheet.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

@RoutePage()
class MapPage extends StatelessWidget {
  /// What to show at first, for the map of an album
  final LatLngBounds? initialBounds;

  const MapPage({super.key, this.initialBounds});

  Future<void> onSettingsPressed(BuildContext context) {
    return showModalBottomSheet(
      elevation: 0.0,
      showDragHandle: true,
      isScrollControlled: true,
      context: context,
      builder: (_) => const MapSettingsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      body: Stack(
        children: [
          MapView(initialBounds: initialBounds),
          Positioned(
            left: 20,
            top: 70,
            child: IconButton.filled(
              color: Colors.white,
              tooltip: context.t.back,
              onPressed: () => ContextHelper(context).pop(),
              icon: const Icon(Icons.arrow_back_ios_new_rounded),
              style: IconButton.styleFrom(
                padding: const EdgeInsets.all(8),
                backgroundColor: Colors.indigo,
                shadowColor: Colors.black26,
                elevation: 4,
              ),
            ),
          ),
          // (what is set there doesn't apply to an album)
          if (initialBounds == null) ...[
            const Positioned(left: 68, right: 68, top: 70, child: Center(child: MapFilterChip())),
            Positioned(
              right: 20,
              top: 70,
              child: IconButton.filled(
                color: Colors.white,
                tooltip: context.t.more,
                onPressed: () => onSettingsPressed(context),
                icon: const Icon(Icons.more_vert_rounded),
                style: IconButton.styleFrom(
                  padding: const EdgeInsets.all(8),
                  backgroundColor: Colors.indigo,
                  shadowColor: Colors.black26,
                  elevation: 4,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
