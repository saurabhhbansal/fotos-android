import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/unstack.action.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../../../service.mocks.dart';
import '../../factories/remote_asset_factory.dart';
import '../presentation_context.dart';

void main() {
  late PresentationContext context;
  late MockAssetService assetService;

  setUp(() async {
    context = await PresentationContext.create();
    assetService = context.service.asset.service;
  });

  tearDown(() async {
    await context.dispose();
  });

  RemoteAsset owned({String? stackId}) => RemoteAssetFactory.create(ownerId: context.currentUser.id, stackId: stackId);

  Future<void> pumpUnstack(WidgetTester tester, Set<BaseAsset> selection) =>
      tester.pumpTestAction(context, const UnstackAction(source: .timeline), overrides: context.selected(selection));

  group('UnstackAction', () {
    testWidgets('takes each selected stack apart once', (tester) async {
      await pumpUnstack(tester, {owned(stackId: 'stack'), owned(stackId: 'stack'), owned()});

      verify(() => assetService.unstack(['stack'])).called(1);
    });

    testWidgets('clears the selection once it succeeds', (tester) async {
      await pumpUnstack(tester, {owned(stackId: 'stack')});
      await tester.pumpAndSettle();

      expect(find.byType(ImmichIconButton), findsNothing, reason: 'an empty selection hides the action');
    });

    testWidgets('is hidden when no selected asset is stacked, so that nothing is stacked by hand', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: UnstackAction(source: .timeline)),
        overrides: context.selected({owned(), owned()}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('leaves the stacks of others alone', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: UnstackAction(source: .timeline)),
        overrides: context.selected({RemoteAssetFactory.create(stackId: 'theirs')}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });
  });
}
