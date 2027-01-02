import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_page.widget.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/video_viewer.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/motion_playback.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../../unit/factories/remote_asset_factory.dart';
import '../../../unit/presentation/presentation_context.dart';

class _Timeline extends TimelineService {
  final List<BaseAsset> assets;

  _Timeline(this.assets)
    : super((
        assetSource: (_, _) async => [],
        bucketSource: () => Stream.value([Bucket(assetCount: assets.length)]),
        origin: TimelineOrigin.main,
      ));

  @override
  int get totalAssets => assets.length;

  @override
  BaseAsset? getAssetSafe(int index) => assets.elementAtOrNull(index);
}

void main() {
  late PresentationContext context;
  final live = RemoteAssetFactory.create().copyWith(livePhotoVideoId: 'motion-1');
  final nextLive = RemoteAssetFactory.create().copyWith(livePhotoVideoId: 'motion-2');
  final still = RemoteAssetFactory.create();

  setUp(() async {
    context = await PresentationContext.create();
    for (final asset in [live, nextLive, still]) {
      when(() => context.service.asset.service.watchAsset(asset)).thenAnswer((_) => const Stream.empty());
      when(() => context.service.asset.service.getAsset(asset)).thenAnswer((_) async => asset);
    }
  });
  tearDown(() => context.dispose());

  Future<ProviderContainer> open(WidgetTester tester) async {
    await tester.pumpTestWidget(
      context,
      const Row(
        children: [
          Expanded(child: AssetPage(index: 0, heroOffset: 0)),
          Expanded(child: AssetPage(index: 1, heroOffset: 0)),
          Expanded(child: AssetPage(index: 2, heroOffset: 0)),
        ],
      ),
      overrides: [
        timelineServiceProvider.overrideWithValue(_Timeline([live, nextLive, still])),
      ],
      expectSettle: false,
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(AssetPage).first));
    container.read(assetViewerProvider.notifier).setAsset(live);
    await tester.pump();
    return container;
  }

  Set<BaseAsset> playing(WidgetTester tester) =>
      tester.widgetList<NativeVideoViewer>(find.byType(NativeVideoViewer)).map((viewer) => viewer.asset).toSet();

  testWidgets('only the photo on the screen moves, and leaving it ends the motion', (tester) async {
    final container = await open(tester);
    container.read(motionPlaybackProvider.notifier).state = MotionPlayback.started;
    await tester.pump();
    expect(playing(tester), {live});

    container.read(assetViewerProvider.notifier).setAsset(nextLive);
    await tester.pump();
    expect(playing(tester), isEmpty);
    expect(container.read(motionPlaybackProvider), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a still photo never opens in the video player', (tester) async {
    final container = await open(tester);
    container.read(assetViewerProvider.notifier).setAsset(still);
    container.read(motionPlaybackProvider.notifier).state = MotionPlayback.started;
    await tester.pump();
    expect(playing(tester), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the motion of a held photo ends with the finger', (tester) async {
    final container = await open(tester);
    final finger = await tester.startGesture(tester.getCenter(find.byType(AssetPage).first));
    await tester.pump(const Duration(milliseconds: 600));
    expect(container.read(motionPlaybackProvider), MotionPlayback.held);
    await finger.up();
    await tester.pump();
    expect(container.read(motionPlaybackProvider), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  NativeVideoViewer viewer(WidgetTester tester) => tester.widget(find.byType(NativeVideoViewer));

  testWidgets('a photo that comes to rest moves once, without sound', (tester) async {
    final container = await open(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(playing(tester), isEmpty);

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(playing(tester), {live});
    expect((viewer(tester).sound, viewer(tester).loopOverride), (VideoSound.off, false));

    // it is over, and does not begin again
    container.read(motionPlaybackProvider.notifier).state = null;
    await tester.pump(const Duration(seconds: 2));
    expect(playing(tester), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a finger on a photo that is moving keeps it going, with sound', (tester) async {
    final container = await open(tester);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    final finger = await tester.startGesture(tester.getCenter(find.byType(AssetPage).first));
    await tester.pump(const Duration(milliseconds: 600));
    expect(container.read(motionPlaybackProvider), MotionPlayback.held);
    expect((viewer(tester).sound, viewer(tester).loopOverride), (VideoSound.on, true));

    await finger.up();
    await tester.pump();
    expect(playing(tester), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
