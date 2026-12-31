import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/asset_list_timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/device.provider.dart';

/// The photos of one device
@RoutePage()
class DevicePhotosPage extends ConsumerWidget {
  final String id;
  final String name;

  const DevicePhotosPage({super.key, required this.id, required this.name});

  @override
  Widget build(BuildContext context, WidgetRef ref) => AssetListTimeline(
    photos: ref.watch(photosOfDeviceProvider(id)),
    title: name,
    empty: context.t.device_photos_empty,
  );
}
