import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

/// A page with photos that were picked by some rule, by day
class AssetListTimeline extends StatelessWidget {
  final AsyncValue<List<BaseAsset>> photos;
  final String title;

  /// Said when there are none
  final String empty;

  final Widget Function(Color? iconColor, List<Shadow> iconShadows)? menuBuilder;

  const AssetListTimeline({
    super.key,
    required this.photos,
    required this.title,
    required this.empty,
    this.menuBuilder,
  });

  @override
  Widget build(BuildContext context) => switch (photos) {
    AsyncData(:final value) when value.isNotEmpty => ProviderScope(
      // other photos, another timeline
      key: ObjectKey(value),
      overrides: [
        timelineServiceProvider.overrideWith((ref) {
          final service = ref.watch(timelineFactoryProvider).fromAssetsWithBuckets(value, TimelineOrigin.category);
          ref.onDispose(service.dispose);
          return service;
        }),
      ],
      child: Timeline(appBar: MesmerizingSliverAppBar(title: title, menuBuilder: menuBuilder)),
    ),
    _ => Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: photos.isLoading
            ? const CircularProgressIndicator()
            : Text(
                photos.hasError ? context.t.scaffold_body_error_occurred : empty,
                textAlign: TextAlign.center,
                style: context.textTheme.bodyLarge,
              ),
      ),
    ),
  };
}
