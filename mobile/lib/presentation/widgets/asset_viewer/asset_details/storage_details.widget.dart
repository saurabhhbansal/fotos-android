import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/asset_places.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/asset_places.provider.dart';
import 'package:immich_mobile/utils/bytes_units.dart';

/// The two places a photo can be in, side by side, this phone and Drime, each with what is kept there and how much room
/// it takes. As the storage card of the iPhone app.
class StorageDetails extends ConsumerWidget {
  final BaseAsset asset;
  final ExifInfo? exifInfo;

  const StorageDetails({super.key, required this.asset, this.exifInfo});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final places = ref.watch(assetPlacesProvider(asset)).valueOrNull;
    if (places == null) {
      return const SizedBox.shrink();
    }

    final t = context.t;
    final phone = switch (places.phone) {
      OnPhone.original => t.places_original,
      OnPhone.smallCopy => t.places_small_copy,
      OnPhone.nothing => t.places_not_here,
    };
    final drime = switch (places.drime) {
      InDrime.safe => t.places_original,
      InDrime.inTrash => t.places_in_trash,
      InDrime.missing => t.places_not_backed_up,
    };
    // the same content has the same size, whichever place told it
    final drimeBytes = places.drime == InDrime.missing ? null : exifInfo?.fileSize ?? places.phoneBytes;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Card(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: context.colorScheme.surfaceContainer,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _Place(
                      icon: Icons.smartphone,
                      size: places.phone == OnPhone.nothing ? null : places.phoneBytes,
                      detail: phone,
                      label: t.places_on_phone_label(value: phone),
                      isDimmed: places.phone != OnPhone.original,
                    ),
                  ),
                  Expanded(
                    child: _Place(
                      icon: Icons.cloud_outlined,
                      size: drimeBytes,
                      detail: drime,
                      label: t.places_in_drime_label(value: drime),
                      isDimmed: places.drime == InDrime.missing,
                      badge: places.drime == InDrime.safe
                          ? const Icon(Icons.check_circle, size: 16, color: Colors.green)
                          : const Icon(Icons.error, size: 16, color: Colors.orange),
                    ),
                  ),
                ],
              ),
              if (places.hasExtraCopy)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(
                    t.places_extra_copy,
                    style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Place extends StatelessWidget {
  final IconData icon;
  final int? size;
  final String detail;
  final String label;

  /// The original is not here
  final bool isDimmed;
  final Widget? badge;

  const _Place({
    required this.icon,
    required this.size,
    required this.detail,
    required this.label,
    required this.isDimmed,
    this.badge,
  });

  @override
  Widget build(BuildContext context) {
    final size = this.size;
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(icon, size: 28, color: context.colorScheme.onSurface.withValues(alpha: isDimmed ? 0.4 : 1)),
                if (badge case final badge?) Positioned(right: -4, bottom: -4, child: badge),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(size == null ? '–' : formatBytes(size), style: context.textTheme.labelLarge),
                  Text(
                    detail,
                    style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
