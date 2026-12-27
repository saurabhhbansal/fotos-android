import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/featured.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

@RoutePage()
class FeaturedPage extends ConsumerWidget {
  const FeaturedPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final photos = ref.watch(featuredProvider);
    return switch (photos) {
      AsyncData(:final value) when value.isNotEmpty => ProviderScope(
        // other photos, another timeline
        key: ObjectKey(value),
        overrides: [
          timelineServiceProvider.overrideWith((ref) {
            final service = ref.watch(timelineFactoryProvider).fromAssetsWithBuckets(value, TimelineOrigin.featured);
            ref.onDispose(service.dispose);
            return service;
          }),
        ],
        child: Timeline(appBar: MesmerizingSliverAppBar(title: context.t.featured_photos)),
      ),
      _ => Scaffold(
        appBar: AppBar(title: Text(context.t.featured_photos)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: photos.isLoading
                ? const CircularProgressIndicator()
                : Text(
                    photos.hasError ? context.t.featured_photos_error : context.t.featured_photos_empty,
                    textAlign: TextAlign.center,
                    style: context.textTheme.bodyLarge,
                  ),
          ),
        ),
      ),
    };
  }
}
