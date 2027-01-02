import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/download.action.dart';
import 'package:immich_ui/immich_ui.dart';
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

  RemoteAsset owned() => RemoteAssetFactory.create(ownerId: context.currentUser.id);

  group('DownloadAction', () {
    testWidgets('is offered for a photo in Drime', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: DownloadAction(source: .timeline)),
        overrides: context.selected({owned()}),
      );

      expect(find.byType(ImmichIconButton), findsOneWidget);
    });

    testWidgets('is hidden when nothing remote is selected', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: DownloadAction(source: .timeline)),
        overrides: context.selected({LocalAssetFactory.create()}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('is not offered for a photo in the locked folder', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: DownloadAction(source: .timeline)),
        overrides: context.selected({owned().copyWith(visibility: .locked)}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });
  });
}
