import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/edit_location.action.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/sheet_tile.widget.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/asset_viewer/detail_panel/exif_map.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

/// Without this Android leaves the place out of every photo it hands over.
final _mayReadPlaceProvider = FutureProvider.autoDispose<bool>(
  (ref) async =>
      await ref.watch(permissionRepositoryProvider).getStatus(DevicePermission.mediaLocation) ==
      DevicePermissionStatus.granted,
);

class LocationDetails extends ConsumerStatefulWidget {
  final BaseAsset asset;
  final ExifInfo? exifInfo;

  const LocationDetails({super.key, required this.asset, this.exifInfo});

  @override
  ConsumerState createState() => _LocationDetailsState();
}

class _LocationDetailsState extends ConsumerState<LocationDetails> {
  MapLibreMapController? _mapController;

  String? _getLocationName(ExifInfo? exifInfo) {
    if (exifInfo == null) {
      return null;
    }

    final names = [exifInfo.city, exifInfo.state ?? exifInfo.country].nonNulls;
    return names.isEmpty ? null : names.join(', ');
  }

  Future<void> _allowPlace(BaseAsset asset) async {
    final permissions = ref.read(permissionRepositoryProvider);
    final status = await permissions.request(DevicePermission.mediaLocation);
    if (status == DevicePermissionStatus.permanentlyDenied) {
      await permissions.openSettings();
    }
    if (mounted) {
      ref.invalidate(_mayReadPlaceProvider);
      ref.invalidate(assetExifProvider(asset));
    }
  }

  void _onMapCreated(MapLibreMapController controller) {
    _mapController = controller;
  }

  @override
  void didUpdateWidget(LocationDetails oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.exifInfo != oldWidget.exifInfo) {
      final exif = widget.exifInfo;
      if (exif != null && exif.hasCoordinates) {
        unawaited(_mapController?.moveCamera(CameraUpdate.newLatLng(LatLng(exif.latitude!, exif.longitude!))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final asset = widget.asset;
    final exifInfo = widget.exifInfo;
    final hasCoordinates = exifInfo?.hasCoordinates ?? false;

    if (asset is LocalAsset &&
        !hasCoordinates &&
        exifInfo != null &&
        ref.watch(_mayReadPlaceProvider).valueOrNull == false) {
      return SheetTile(
        title: context.t.location_not_allowed,
        titleStyle: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
        leading: const Icon(Icons.location_off_outlined),
        onTap: () => _allowPlace(asset),
      );
    }

    final editLocation = const EditLocationAction(source: .viewer).create(context, ref);
    final locationName = _getLocationName(exifInfo);
    final coordinates = "${exifInfo?.latitude?.toStringAsFixed(4)}, ${exifInfo?.longitude?.toStringAsFixed(4)}";

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SheetTile(
            title: context.t.location,
            titleStyle: context.textTheme.labelLarge?.copyWith(color: context.colorScheme.onSurfaceSecondary),
            trailing: hasCoordinates && editLocation != null ? const Icon(Icons.edit_location_alt, size: 20) : null,
            onTap: editLocation?.onAction,
          ),
          if (hasCoordinates)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: context.isMobile ? 16.0 : 56.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExifMap(
                    exifInfo: exifInfo!,
                    markerId: asset.remoteId,
                    markerAssetThumbhash: asset is RemoteAsset ? asset.thumbHash : null,
                    onMapCreated: _onMapCreated,
                  ),
                  const SizedBox(height: 16),
                  if (locationName != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4.0),
                      child: Text(locationName, style: context.textTheme.labelLarge),
                    ),
                  Text(
                    coordinates,
                    style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
                  ),
                  TextButton.icon(
                    onPressed: () => unawaited(
                      context.pushRoute(
                        NearbyPhotosRoute(latitude: exifInfo.latitude!, longitude: exifInfo.longitude!),
                      ),
                    ),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(context.t.photos_nearby),
                  ),
                ],
              ),
            ),
          if (!hasCoordinates && editLocation != null)
            SheetTile(
              title: context.t.add_a_location,
              titleStyle: context.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: context.primaryColor,
              ),
              leading: const Icon(Icons.location_off),
              onTap: editLocation.onAction,
            ),
        ],
      ),
    );
  }
}
