import 'dart:async';
import 'dart:math' as math;

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/config/app_config.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/tile_motion.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../../fixtures/asset.stub.dart';
import '../../../unit/presentation/presentation_context.dart';

void main() {
  setUpAll(() => registerFallbackValue(LocalAssetStub.image1));

  testWidgets('deleting a photo lets the others slide into the gap', (tester) async {
    final assets = List<BaseAsset>.generate(12, (i) => LocalAssetStub.image1.copyWith(id: 'a$i'));
    final buckets = StreamController<List<Bucket>>.broadcast();
    List<Bucket> bucketsOf() => [TimeBucket(date: DateTime(2025), assetCount: assets.length)];
    final service = TimelineService((
      assetSource: (i, n) async => assets.sublist(i, math.min(i + n, assets.length)),
      bucketSource: () async* {
        yield bucketsOf();
        yield* buckets.stream;
      },
      origin: TimelineOrigin.main,
    ));
    addTearDown(() => unawaited(service.dispose()));
    addTearDown(() => unawaited(buckets.close()));
    final context = await PresentationContext.create();
    addTearDown(context.dispose);
    when(() => context.service.asset.service.watchAsset(any())).thenAnswer((_) => const Stream.empty());

    final router = RootStackRouter.build(
      routes: [
        AutoRoute(
          initial: true,
          page: PageInfo(
            'Timeline',
            builder: (_) =>
                const Scaffold(body: Timeline(withScrubber: false, groupBy: GroupAssetsBy.none, appBar: null)),
          ),
        ),
      ],
    );

    await tester.pumpTestWidget(
      context,
      Router.withConfig(config: router.config()),
      overrides: [
        timelineServiceProvider.overrideWithValue(service),
        appConfigProvider.overrideWithValue(const AppConfig()),
      ],
      expectSettle: false,
    );
    await tester.pump();
    await tester.pump();

    Finder tile(String id) => find.byWidgetPredicate((widget) => widget is ThumbnailTile && widget.asset?.id == id);
    RenderMovingTile moving(String id) =>
        tester.renderObject(find.ancestor(of: tile(id), matching: find.byType(MovingTile))) as RenderMovingTile;
    final second = tester.getTopLeft(tile('a1'));

    assets.removeAt(0);
    buckets.add(bucketsOf());
    await tester.pump();
    await tester.pump();

    expect(tile('a0'), findsNothing);
    final first = tester.getTopLeft(tile('a1'));
    expect(first, isNot(second), reason: 'it has the place of the one that went');
    expect(first + moving('a1').shift, second, reason: 'painted where it was');

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(moving('a1').shift, Offset.zero);
  });
}
