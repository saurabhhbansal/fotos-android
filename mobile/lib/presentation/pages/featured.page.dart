import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/followed_timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/featured.provider.dart';

@RoutePage()
class FeaturedPage extends StatelessWidget {
  const FeaturedPage({super.key});

  @override
  Widget build(BuildContext context) => FollowedTimeline(
    photos: featuredProvider,
    origin: TimelineOrigin.featured,
    title: context.t.featured_photos,
    empty: context.t.featured_photos_empty,
    error: context.t.featured_photos_error,
  );
}
