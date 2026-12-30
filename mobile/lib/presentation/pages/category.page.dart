import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

extension PhotoKindLook on PhotoKind {
  String title(BuildContext context) => switch (this) {
    .videos => context.t.videos,
    .selfies => context.t.selfies,
    .livePhotos => context.t.live_photos,
    .portrait => context.t.kind_portrait,
    .spatial => context.t.spatial,
    .longExposure => context.t.long_exposure,
    .panoramas => context.t.panoramas,
    .timeLapse => context.t.time_lapse,
    .sloMo => context.t.slo_mo,
    .cinematic => context.t.cinematic,
    .bursts => context.t.bursts,
    .screenshots => context.t.screenshots,
    .screenRecordings => context.t.screen_recordings,
    .animated => context.t.animated,
    .raw => context.t.raw_photos,
    .proRes => context.t.prores,
    .capturedByMe => context.t.captured_by_me,
    .identityDocuments => context.t.identity_documents,
    .receipts => context.t.receipts,
    .handwriting => context.t.handwriting,
    .illustrations => context.t.illustrations,
    .qrCodes => context.t.qr_codes,
    .recentlySaved => context.t.recently_saved,
    .recentlyViewed => context.t.recently_viewed,
    .recentlyEdited => context.t.recently_edited,
    .recentlyShared => context.t.recently_shared,
    .documents => context.t.documents,
    .imports => context.t.imports,
  };

  IconData get icon => switch (this) {
    .videos => Icons.videocam_outlined,
    .selfies => Icons.portrait_outlined,
    .livePhotos => Icons.motion_photos_on_outlined,
    .portrait => Icons.person_outline_rounded,
    .spatial => Icons.view_in_ar_outlined,
    .longExposure => Icons.exposure_outlined,
    .panoramas => Icons.panorama_horizontal_outlined,
    .timeLapse => Icons.timelapse_rounded,
    .sloMo => Icons.slow_motion_video_rounded,
    .cinematic => Icons.movie_outlined,
    .bursts => Icons.burst_mode_outlined,
    .screenshots => Icons.screenshot_outlined,
    .screenRecordings => Icons.radio_button_checked_rounded,
    .animated => Icons.gif_box_outlined,
    .raw => Icons.raw_on_rounded,
    .proRes => Icons.high_quality_outlined,
    .capturedByMe => Icons.photo_camera_outlined,
    .identityDocuments => Icons.badge_outlined,
    .receipts => Icons.receipt_long_outlined,
    .handwriting => Icons.draw_outlined,
    .illustrations => Icons.brush_outlined,
    .qrCodes => Icons.qr_code_rounded,
    .recentlySaved => Icons.save_alt_rounded,
    .recentlyViewed => Icons.visibility_outlined,
    .recentlyEdited => Icons.tune_rounded,
    .recentlyShared => Icons.share_outlined,
    .documents => Icons.description_outlined,
    .imports => Icons.move_to_inbox_outlined,
  };
}

/// All photos of a kind
@RoutePage()
class CategoryPage extends ConsumerWidget {
  final PhotoKind kind;

  const CategoryPage({super.key, required this.kind});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final photos = ref.watch(photosOfKindProvider(kind));
    return switch (photos) {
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
        child: Timeline(appBar: MesmerizingSliverAppBar(title: kind.title(context))),
      ),
      _ => Scaffold(
        appBar: AppBar(title: Text(kind.title(context))),
        body: Center(
          child: photos.isLoading
              ? const CircularProgressIndicator()
              : Text(
                  photos.hasError ? context.t.scaffold_body_error_occurred : context.t.kind_empty,
                  textAlign: TextAlign.center,
                  style: context.textTheme.bodyLarge,
                ),
        ),
      ),
    };
  }
}
