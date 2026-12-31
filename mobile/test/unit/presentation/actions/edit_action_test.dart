import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/edit_asset.action.dart';
import 'package:immich_mobile/presentation/actions/edit_datetime.action.dart';
import 'package:immich_mobile/presentation/actions/edit_location.action.dart';
import 'package:immich_mobile/utils/option.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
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

  RemoteAsset owned({AssetType type = .image}) =>
      RemoteAssetFactory.create(ownerId: context.currentUser.id, type: type);

  late BuildContext actionContext;
  late WidgetRef actionRef;

  Future<void> pumpAction(WidgetTester tester, ActionBuilder action, Set<BaseAsset> selection) => tester.pumpTestWidget(
    context,
    Consumer(
      builder: (widgetContext, ref, _) {
        actionContext = widgetContext;
        actionRef = ref;
        return ActionIconButton(action: action);
      },
    ),
    overrides: context.selected(selection),
  );

  group('EditAssetAction', () {
    Future<void> pumpEditAsset(WidgetTester tester, Set<BaseAsset> selection) =>
        pumpAction(tester, const EditAssetAction(source: .timeline), selection);

    testWidgets('offers to edit a single owned editable asset', (tester) async {
      await pumpEditAsset(tester, {owned()});

      expect(find.byType(ImmichIconButton), findsOneWidget);
    });

    testWidgets('is hidden for more than one asset', (tester) async {
      await pumpEditAsset(tester, {owned(), owned()});

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('is hidden for an asset owned by someone else', (tester) async {
      await pumpEditAsset(tester, {RemoteAssetFactory.create()});

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('is hidden for a non-editable asset', (tester) async {
      await pumpEditAsset(tester, {owned(type: .video)});

      expect(find.byType(ImmichIconButton), findsNothing);
    });
  });

  group('EditLocationAction', () {
    testWidgets('offers to edit an owned remote asset', (tester) async {
      await pumpAction(tester, const EditLocationAction(source: .timeline), {owned()});

      expect(find.byType(ImmichIconButton), findsOneWidget);
    });

    testWidgets('is hidden without any owned remote asset', (tester) async {
      await pumpAction(tester, const EditLocationAction(source: .timeline), {RemoteAssetFactory.create()});

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('saves the location against every owned asset and toasts the count', (tester) async {
      final mine = owned();
      final theirs = RemoteAssetFactory.create();

      await pumpAction(tester, const EditLocationAction(source: .timeline), {mine, theirs});
      await saveLocation(actionContext, actionRef, [mine.id], const LatLng(1, 2));
      await tester.pumpAndSettle();

      final location =
          verify(() => assetService.update([mine.id], location: captureAny(named: 'location'))).captured.single
              as Option<LatLng>;
      expect(location.unwrapOrNull?.latitude, 1);
      expect(location.unwrapOrNull?.longitude, 2);
    });
  });

  group('EditDateTimeAction', () {
    testWidgets('offers to edit an owned remote asset', (tester) async {
      await pumpAction(tester, const EditDateTimeAction(source: .timeline), {owned()});

      expect(find.byType(ImmichIconButton), findsOneWidget);
    });

    testWidgets('is hidden without any owned remote asset', (tester) async {
      await pumpAction(tester, const EditDateTimeAction(source: .timeline), {RemoteAssetFactory.create()});

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('saves the date against every owned asset and toasts the count', (tester) async {
      const picked = '2026-06-10T19:15:00.000+06:00';
      final mine = owned();
      final theirs = RemoteAssetFactory.create();

      await pumpAction(tester, const EditDateTimeAction(source: .timeline), {mine, theirs});
      await saveDateTime(actionContext, actionRef, [mine.id], picked);
      await tester.pumpAndSettle();

      verify(() => assetService.update([mine.id], dateTime: const Some(picked))).called(1);
    });

    testWidgets('moves several photos by the distance between what was shown and what was picked', (tester) async {
      final photos = [owned(), owned(), owned()];
      final ids = [for (final photo in photos) photo.id];
      when(() => assetService.moveDates(any(), any())).thenAnswer((_) async {});

      await pumpAction(tester, const EditDateTimeAction(source: .timeline), {...photos});
      final minutes = minutesBetween(DateTime(2026, 6, 10, 19, 15, 42), '2026-06-11T18:14:00-04:00');
      expect(minutes, 23 * 60 - 1);
      await saveDateShift(actionContext, actionRef, ids, minutes);
      await tester.pumpAndSettle();
      verify(() => assetService.moveDates(ids, minutes)).called(1);

      expect(minutesBetween(DateTime(2026, 6, 10, 19, 15, 42), '2026-06-10T19:15:00+02:00'), 0);
      await saveDateShift(actionContext, actionRef, ids, 0);
      verifyNever(() => assetService.moveDates(any(), any()));
    });
  });
}
