import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/lock.action.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../../../service.mocks.dart';
import '../../factories/local_asset_factory.dart';
import '../../factories/remote_asset_factory.dart';
import '../presentation_context.dart';

void main() {
  late PresentationContext context;
  late MockAssetService assetService;
  late MockCleanupService cleanupService;

  setUp(() async {
    context = await PresentationContext.create();
    assetService = context.service.asset.service;
    cleanupService = context.service.cleanup.service;
  });

  tearDown(() async {
    await context.dispose();
  });

  RemoteAsset owned({AssetVisibility visibility = .timeline}) =>
      RemoteAssetFactory.create(ownerId: context.currentUser.id, visibility: visibility);

  Future<void> pumpLock(WidgetTester tester, Set<BaseAsset> selection) => tester.pumpTestAction(
    context,
    const LockAction(source: .timeline),
    overrides: [
      ...context.selected(selection),
      foregroundUploadServiceProvider.overrideWithValue(context.service.upload),
    ],
  );

  /// What was asked to leave the phone, and which uploads it was told about
  VerificationResult removed() => verify(
    () => cleanupService.removeStoredInDrime(
      captureAny(),
      uploaded: captureAny(named: 'uploaded'),
      progress: any(named: 'progress'),
      isCancelled: any(named: 'isCancelled'),
      trash: false,
    ),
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

    testWidgets('removes the local copies of the assets it locks', (tester) async {
      final merged = RemoteAssetFactory.create(ownerId: context.currentUser.id, localId: 'local-1');
      final remoteOnly = owned();

      await pumpLock(tester, {merged, remoteOnly});
      await respondToDialog(tester, confirm: true);

      expect(removed().captured, [
        ['local-1'],
        const <String, String>{},
      ]);
      verifyNever(() => assetService.deleteLocal(any(), trash: any(named: 'trash')));
    });

    testWidgets('takes every file of the phone with the same content', (tester) async {
      final asset = owned();
      when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['camera', 'chat']);

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);

      verify(() => assetService.update([asset.id], visibility: const .some(.locked))).called(1);
      expect(removed().captured, [
        ['camera', 'chat'],
        const <String, String>{},
      ]);
      // (the one of a messenger is not backed up: it was read before)
      verifyInOrder([
        () => context.service.phoneFiles.readLike([asset]),
        () => assetService.getPhoneFiles([asset]),
      ]);
    });

    testWidgets('says how many files stayed', (tester) async {
      final asset = owned();
      when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['camera', 'chat', 'download']);
      when(context.service.cleanup.removeStoredInDrime).thenAnswer((_) async => (deleted: 1, kept: 2));

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);

      expect(
        find.text(StaticTranslations.instance.move_to_lock_folder_partial_prompt(count: 1, files: 2)),
        findsOneWidget,
      );
    });

    testWidgets('takes the small copy of a photo that left the phone before', (tester) async {
      final asset = owned();

      await pumpLock(tester, {asset});
      await tester.pumpAndSettle();

      verifyInOrder([
        () => assetService.update([asset.id], visibility: const .some(.locked)),
        () => cleanupService.hideSmallCopies([asset.id]),
      ]);
      expect(find.text(StaticTranslations.instance.move_to_lock_folder_action_prompt(count: 1)), findsOneWidget);
    });

    testWidgets('says that a small copy is still on the phone', (tester) async {
      final asset = owned();
      when(context.service.cleanup.hideSmallCopies).thenAnswer((_) async => {asset.id});

      await pumpLock(tester, {asset});
      await tester.pumpAndSettle();

      expect(find.textContaining(StaticTranslations.instance.small_copies_stay(count: 1)), findsOneWidget);
    });

    testWidgets('leaves small copies alone when unlocking', (tester) async {
      await pumpLock(tester, {owned(visibility: .locked)});

      verifyNever(context.service.cleanup.hideSmallCopies);
    });

    testWidgets('hides, and says what stays, when Drime can not be asked', (tester) async {
      final merged = RemoteAssetFactory.create(ownerId: context.currentUser.id, localId: 'local-1');
      when(context.service.cleanup.removeStoredInDrime).thenThrow(const DrimeException(502, 'No connection.'));

      await pumpLock(tester, {merged});
      await respondToDialog(tester, confirm: true);

      verify(() => assetService.update([merged.id], visibility: const .some(.locked))).called(1);
      expect(
        find.textContaining(StaticTranslations.instance.move_to_lock_folder_partial_prompt(count: 1, files: 1)),
        findsOneWidget,
      );
    });

    testWidgets('backs up what is only on the phone, then hides and removes it', (tester) async {
      final asset = LocalAssetFactory.create();
      when(
        () => context.service.upload.uploadManual(
          any(),
          cancelToken: any(named: 'cancelToken'),
          callbacks: any(named: 'callbacks'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#callbacks] as UploadCallbacks).onSuccess?.call(asset.id, 'in-drime');
      });
      // the same file lies in another folder as well
      when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => [asset.id, 'twin']);

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);
      await tester.pump(const Duration(seconds: 3));

      verify(() => assetService.update(['in-drime'], visibility: const .some(.locked))).called(1);
      expect(removed().captured, [
        [asset.id, 'twin'],
        {asset.id: 'in-drime', 'twin': 'in-drime'},
      ]);
    });

    testWidgets('neither hides nor removes what could not be backed up', (tester) async {
      final asset = LocalAssetFactory.create();
      when(
        () => context.service.upload.uploadManual(
          any(),
          cancelToken: any(named: 'cancelToken'),
          callbacks: any(named: 'callbacks'),
        ),
      ).thenAnswer((invocation) async {
        (invocation.namedArguments[#callbacks] as UploadCallbacks).onError?.call(asset.id, 'offline');
      });

      await pumpLock(tester, {asset});
      await respondToDialog(tester, confirm: true);
      await tester.pump(const Duration(seconds: 3));

      verifyNever(() => assetService.update(any(), visibility: any(named: 'visibility')));
      verifyNever(context.service.cleanup.removeStoredInDrime);
    });

    testWidgets('does nothing when the warning is cancelled', (tester) async {
      final merged = RemoteAssetFactory.create(ownerId: context.currentUser.id, localId: 'local-1');

      await pumpLock(tester, {merged});
      await respondToDialog(tester, confirm: false);

      verifyNever(() => assetService.update(any(), visibility: any(named: 'visibility')));
      verifyNever(context.service.cleanup.removeStoredInDrime);
    });

    testWidgets('locks remote-only assets without a warning', (tester) async {
      final remoteOnly = owned();

      await pumpLock(tester, {remoteOnly});

      expect(find.byType(ConfirmDialog), findsNothing);
      verify(() => assetService.update([remoteOnly.id], visibility: const .some(.locked))).called(1);
    });

    testWidgets('leaves the local copies alone when unlocking', (tester) async {
      final merged = RemoteAssetFactory.create(
        ownerId: context.currentUser.id,
        localId: 'local-1',
        visibility: .locked,
      );

      await pumpLock(tester, {merged});

      verifyNever(context.service.cleanup.removeStoredInDrime);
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
