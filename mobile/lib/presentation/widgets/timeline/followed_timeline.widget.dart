import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

/// Photos by day that [photos] works out again now and then. Other photos go into the same timeline, so that the place in
/// it is kept.
class FollowedTimeline extends ConsumerWidget {
  final ProviderListenable<AsyncValue<List<BaseAsset>>> photos;
  final TimelineOrigin origin;
  final String title;
  final String empty;
  final String error;
  final Widget Function(Color? iconColor, List<Shadow> iconShadows)? menuBuilder;

  const FollowedTimeline({
    super.key,
    required this.photos,
    required this.origin,
    required this.title,
    required this.empty,
    required this.error,
    this.menuBuilder,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(photos);
    return switch (now) {
      AsyncValue(valueOrNull: final value?) when value.isNotEmpty => ProviderScope(
        overrides: [
          timelineServiceProvider.overrideWith((ref) {
            final updates = StreamController<List<BaseAsset>>.broadcast();
            ref.listen(photos, (_, next) {
              if (next.valueOrNull case final photos?) {
                updates.add(photos);
              }
            });
            final service = ref
                .watch(timelineFactoryProvider)
                .fromAssetsWithBuckets(value, origin, updates: updates.stream);
            ref.onDispose(() {
              unawaited(service.dispose());
              unawaited(updates.close());
            });
            return service;
          }),
        ],
        child: Timeline(
          appBar: MesmerizingSliverAppBar(title: title, menuBuilder: menuBuilder),
        ),
      ),
      _ => Scaffold(
        appBar: AppBar(title: Text(title), actions: [?menuBuilder?.call(null, const [])]),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: now.isLoading
                ? const CircularProgressIndicator()
                : Text(now.hasError ? error : empty, textAlign: TextAlign.center, style: context.textTheme.bodyLarge),
          ),
        ),
      ),
    };
  }
}
