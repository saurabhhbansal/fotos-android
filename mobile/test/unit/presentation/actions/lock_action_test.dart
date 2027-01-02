import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/hide_finisher.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/lock.action.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/routes.provider.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../../../service.mocks.dart';
import '../../factories/local_asset_factory.dart';
import '../../factories/remote_asset_factory.dart';
import '../presentation_context.dart';

class _MockFinisher extends Mock implements HideFinisher {}

class _Finisher extends HideFinisherNotifier {
  final HideFinisher finisher;

  _Finisher(this.finisher);

  @override
  Future<HideFinisher?> build() async => finisher;
}

void main() {
  late PresentationContext context;
  late MockAssetService assetService;
  late _MockFinisher finisher;

  setUp(() async {
    context = await PresentationContext.create();
    assetService = context.service.asset.service;
    finisher = _MockFinisher();
    when(() => finisher.hide(any(), any())).thenAnswer((_) async => (files: 0, copies: 0));
    when(finisher.putBack).thenAnswer((_) async => 0);
    when(() => finisher.reasons).thenReturn(const []);
  });

  tearDown(() async {
    await context.dispose();
  });

  RemoteAsset owned({AssetVisibility visibility = .timeline}) =>
      RemoteAssetFactory.create(ownerId: context.currentUser.id, visibility: visibility);

  Future<void> pumpLock(WidgetTester tester, Set<BaseAsset> selection, {bool isInside = false}) =>
      tester.pumpTestAction(
        context,
        const LockAction(source: .timeline),
        overrides: [
          ...context.selected(selection),
          hideFinisherProvider.overrideWith(() => _Finisher(finisher)),
          if (isInside) inLockedViewProvider.overrideWithValue(true),
        ],
      );

  Future<void> respondToDialog(WidgetTester tester, {required bool confirm}) async {
    await tester.pumpUntilFound(find.byType(ConfirmDialog));
    expect(find.text(StaticTranslations.instance.move_to_locked_folder), findsOneWidget);
    await tester.tap(find.text(confirm ? StaticTranslations.instance.confirm : StaticTranslations.instance.cancel));
    await tester.pumpAndSettle();
  }

  group('LockAction', () {
    testWidgets('locks the eligible owned assets', (tester) async {
      final asset = owned();

      await pumpLock(tester, {asset});

      verify(() => assetService.update([asset.id], visibility: const .some(.locked))).called(1);
    });

    testWidgets('unlocks the eligible owned assets', (tester) async {
      final asset = owned(visibility: .locked);

      await pumpLock(tester, {asset});

      verify(() => assetService.update([asset.id], visibility: const .some(.timeline))).called(1);
    });

    testWidgets('prioritizes lock when mixed state', (tester) async {
      final unlocked = owned();
      final locked = owned(visibility: .locked);

      await pumpLock(tester, {unlocked, locked});

      verify(() => assetService.update([unlocked.id], visibility: const .some(.locked))).called(1);
      verifyNever(() => assetService.update(any(), visibility: const .some(.timeline)));
    });

    testWidgets('ignores assets owned by someone else', (tester) async {
      final mine = owned();
      final theirs = RemoteAssetFactory.create();

      await pumpLock(tester, {mine, theirs});

      verify(() => assetService.update([mine.id], visibility: const .some(.locked))).called(1);
    });

    testWidgets('locks only the owned assets not already locked', (tester) async {
      final stale = owned();
      final alreadyLocked = owned(visibility: .locked);

      await pumpLock(tester, {stale, alreadyLocked});

      verify(() => assetService.update([stale.id], visibility: const .some(.locked))).called(1);
    });

    testWidgets('takes the files of the assets it locks off the phone', (tester) async {
      final merged = RemoteAssetFactory.create(ownerId: context.currentUser.id, localId: 'local-1');
      final remoteOnly = owned();

      await pumpLock(tester, {merged, remoteOnly});
      await respondToDialog(tester, confirm: true);

      verifyInOrder([
        () => assetService.update([merged.id, remoteOnly.id], visibility: const .some(.locked)),
        () => context.service.phoneFiles.readLike([merged, remoteOnly]),
        () => finisher.hide({'local-1'}, {merged.id, remoteOnly.id}),
      ]);
      expect(find.text(StaticTranslations.instance.move_to_lock_folder_action_prompt(count: 2)), findsOneWidget);
    });

    testWidgets('says that files wait for Wi-Fi', (tester) async {
      final asset = owned();
      when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['camera']);
      when(() => finisher.hide(any(), any())).thenAnswer((_) async => (files: 1, copies: 0));
      when(() => finisher.reasons).thenReturn([(trouble: HideTrouble.wifi, count: 1)]);

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);
      await tester.pumpAndSettle();

      expect(find.text(StaticTranslations.instance.hide_waits_wifi(count: 1)), findsOneWidget);
    });

    testWidgets('says how many files stayed', (tester) async {
      final asset = owned();
      when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['camera', 'chat', 'download']);
      when(() => finisher.hide(any(), any())).thenAnswer((_) async => (files: 2, copies: 0));

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);
      await tester.pumpAndSettle();

      verify(() => finisher.hide({'camera', 'chat', 'download'}, {asset.id})).called(1);
      expect(
        find.text(StaticTranslations.instance.move_to_lock_folder_partial_prompt(count: 1, files: 2)),
        findsOneWidget,
      );
    });

    testWidgets('says that a small copy is still on the phone', (tester) async {
      final asset = owned();
      when(() => finisher.hide(any(), any())).thenAnswer((_) async => (files: 0, copies: 1));

      await pumpLock(tester, {asset});
      await tester.pumpAndSettle();

      expect(find.textContaining(StaticTranslations.instance.small_copies_stay(count: 1)), findsOneWidget);
    });

    testWidgets('unlocking takes nothing off the phone, and brings back what Hide took', (tester) async {
      when(finisher.putBack).thenAnswer((_) async => 1);
      final merged = RemoteAssetFactory.create(
        ownerId: context.currentUser.id,
        localId: 'local-1',
        visibility: .locked,
      );
      await pumpLock(tester, {merged});
      await tester.pumpAndSettle();

      verifyNever(() => finisher.hide(any(), any()));
      verifyInOrder([
        () => assetService.update([merged.id], visibility: const .some(.timeline)),
        finisher.putBack,
      ]);
      expect(find.text(StaticTranslations.instance.unhide_later(count: 1)), findsOneWidget);
    });

    testWidgets('hides also when the removal fails', (tester) async {
      final merged = RemoteAssetFactory.create(ownerId: context.currentUser.id, localId: 'local-1');
      when(() => finisher.hide(any(), any())).thenThrow(const DrimeException(502, 'No connection.'));

      await pumpLock(tester, {merged});
      await respondToDialog(tester, confirm: true);

      verify(() => assetService.update([merged.id], visibility: const .some(.locked))).called(1);
      expect(find.text(StaticTranslations.instance.move_to_lock_folder_action_prompt(count: 1)), findsOneWidget);
    });

    testWidgets('hides what is only on the phone at once, before it is sent', (tester) async {
      final asset = LocalAssetFactory.create();
      final sending = Completer<({int files, int copies})>();
      when(() => finisher.hide(any(), any())).thenAnswer((_) => sending.future);
      // the same file lies in another folder as well
      when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => [asset.id, 'twin']);

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);

      verify(() => assetService.markHidden(any(), isHidden: true)).called(1);
      verify(() => finisher.hide({asset.id, 'twin'}, const {})).called(1);
      expect(find.text(StaticTranslations.instance.move_to_lock_folder_action_prompt(count: 1)), findsOneWidget);
      sending.complete((files: 0, copies: 0));
    });

    testWidgets('says it when a photo could not be read, and leaves it', (tester) async {
      final asset = LocalAssetFactory.create();
      when(() => assetService.markHidden(any(), isHidden: any(named: 'isHidden'))).thenAnswer((_) async => const {});

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);

      expect(find.text(StaticTranslations.instance.hide_unread(count: 1)), findsOneWidget);
      verifyNever(() => finisher.hide(any(), any()));
    });

    testWidgets('in the locked folder a photo that Drime does not have yet is shown again', (tester) async {
      final asset = LocalAssetFactory.create();
      await pumpLock(tester, {asset}, isInside: true);
      await tester.pumpAndSettle();

      verify(() => assetService.markHidden([asset], isHidden: false)).called(1);
      verifyNever(() => finisher.hide(any(), any()));
    });

    testWidgets('does nothing when the warning is cancelled', (tester) async {
      final merged = RemoteAssetFactory.create(ownerId: context.currentUser.id, localId: 'local-1');

      await pumpLock(tester, {merged});
      await respondToDialog(tester, confirm: false);

      verifyNever(() => assetService.update(any(), visibility: any(named: 'visibility')));
      verifyNever(() => finisher.hide(any(), any()));
    });

    testWidgets('locks remote-only assets without a warning', (tester) async {
      final remoteOnly = owned();

      await pumpLock(tester, {remoteOnly});

      expect(find.byType(ConfirmDialog), findsNothing);
      verify(() => assetService.update([remoteOnly.id], visibility: const .some(.locked))).called(1);
    });

    testWidgets('offers an undo that locks the unlocked assets again', (tester) async {
      final asset = owned(visibility: .locked);

      await pumpLock(tester, {asset});
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undo'));
      await tester.pump();

      verify(() => assetService.update([asset.id], visibility: const .some(.locked))).called(1);
    });

    testWidgets('offers no undo for locking', (tester) async {
      await pumpLock(tester, {owned()});
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
    });

    testWidgets('clears the selection once the update succeeds', (tester) async {
      await pumpLock(tester, {owned()});
      await tester.pumpAndSettle();

      expect(find.byType(ImmichIconButton), findsNothing, reason: 'an empty selection hides the action');
    });

    testWidgets('is hidden when none of the selected assets are owned', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: LockAction(source: .timeline)),
        overrides: context.selected({RemoteAssetFactory.create()}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });
  });
}
