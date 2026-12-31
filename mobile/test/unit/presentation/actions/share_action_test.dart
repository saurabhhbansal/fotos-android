import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/config/share_config.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/share.action.dart';
import 'package:immich_mobile/presentation/actions/share_link.action.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../../factories/local_asset_factory.dart';
import '../../factories/remote_asset_factory.dart';
import '../presentation_context.dart';

void main() {
  late PresentationContext context;

  setUp(() async {
    context = await PresentationContext.create();
  });

  tearDown(() async {
    await context.dispose();
  });

  Future<void> pumpShare(WidgetTester tester, {Set<BaseAsset>? selection}) => tester.pumpTestWidget(
    context,
    const ActionIconButton(action: ShareAction(source: .timeline)),
    overrides: [
      ...context.selected(selection ?? {RemoteAssetFactory.create(ownerId: context.currentUser.id)}),
    ],
  );

  List<ShareConfig> sharedOptions() => verify(
    () => context.repository.assetMedia.api.shareAssets(
      any(),
      any(),
      options: captureAny(named: 'options'),
      cancelCompleter: any(named: 'cancelCompleter'),
      onAssetDownloadProgress: any(named: 'onAssetDownloadProgress'),
    ),
  ).captured.cast<ShareConfig>();

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const .new(milliseconds: 300));
  }

  group('ShareAction', () {
    testWidgets('shares the originals', (tester) async {
      await pumpShare(tester);

      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);

      expect(sharedOptions(), [const ShareConfig()]);
    });

    testWidgets('the options are chosen first, and kept', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: ShareOptionsAction(source: .timeline)),
        overrides: [
          ...context.selected({RemoteAssetFactory.create(ownerId: context.currentUser.id)}),
        ],
      );
      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);
      await tester.tap(find.text('Include location'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Share'));
      await settle(tester);
      expect(sharedOptions(), [const ShareConfig(location: false)]);
    });

    testWidgets('is hidden when nothing is selected', (tester) async {
      await pumpShare(tester, selection: const {});

      expect(find.byType(ImmichIconButton), findsNothing);
    });
  });

  group('ShareLinkAction', () {
    testWidgets('offers a link for a remote asset', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: ShareLinkAction(source: .timeline)),
        overrides: context.selected({RemoteAssetFactory.create()}),
      );

      expect(find.byType(ImmichIconButton), findsOneWidget);
    });

    testWidgets('is hidden for a local-only asset', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: ShareLinkAction(source: .timeline)),
        overrides: context.selected({LocalAssetFactory.create()}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });
  });
}
