import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/delete.action.dart';
import 'package:immich_mobile/providers/routes.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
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
    debugDefaultTargetPlatformOverride = null;
    await context.dispose();
  });

  RemoteAsset owned({AssetVisibility visibility = .timeline, DateTime? deletedAt, String? localId}) =>
      RemoteAssetFactory.create(
        ownerId: context.currentUser.id,
        visibility: visibility,
        deletedAt: deletedAt,
        localId: localId,
      );

  Future<void> pumpDelete(WidgetTester tester, Set<BaseAsset> selection, {bool trashEnabled = true}) async {
    if (!trashEnabled) {
      when(
        () => context.service.serverInfo.getServerFeatures(),
      ).thenAnswer((_) async => const .new(trash: false, map: true, oauthEnabled: false, passwordLogin: true));
    }

    await tester.pumpTestWidget(
      context,
      const ActionIconButton(action: DeleteAction(source: .timeline)),
      overrides: context.selected(selection),
    );

    if (!trashEnabled) {
      final scope = ProviderScope.containerOf(tester.element(find.byType(ActionIconButton)), listen: false);
      await scope.read(serverInfoProvider.notifier).getServerFeatures();
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byType(ImmichIconButton));
    await tester.pump();
  }

  Future<void> respondToDialog(WidgetTester tester, {required bool confirm}) async {
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ConfirmDialog), findsOneWidget);
    await tester.tap(find.byType(TextButton).at(confirm ? 1 : 0)); // [cancel, ok]
    await tester.pumpAndSettle();
  }

  group('DeleteAction', () {
    group('trash', () {
      testWidgets('trashes a remote-only owned asset', (tester) async {
        final asset = owned();

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verify(() => assetService.trash([asset.id])).called(1);
        verifyNever(() => assetService.delete(any()));
        verifyNever(() => cleanupService.deleteLocalAssets(any()));
      });

      testWidgets('ignores assets owned by someone else', (tester) async {
        final mine = owned();
        final theirs = RemoteAssetFactory.create();

        await pumpDelete(tester, {mine, theirs});
        await tester.pumpAndSettle();

        verify(() => assetService.trash([mine.id])).called(1);
      });

      testWidgets('trashes a merged asset and removes its device copy', (tester) async {
        when(() => cleanupService.deleteLocalAssets(['local'])).thenAnswer((_) async => 1);
        final asset = owned(localId: 'local');

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verify(() => cleanupService.deleteLocalAssets(['local'])).called(1);
        verify(() => assetService.trash([asset.id])).called(1);
      });

      testWidgets('takes every file of the phone with the same content', (tester) async {
        final asset = owned();
        when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['camera', 'chat']);
        when(() => cleanupService.deleteLocalAssets(['camera', 'chat'])).thenAnswer((_) async => 2);

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verify(() => cleanupService.deleteLocalAssets(['camera', 'chat'])).called(1);
        verify(() => assetService.trash([asset.id])).called(1);
      });

      group('with the same photo in the camera folder and in one that is not backed up', () {
        late RemoteAsset asset;
        late LocalAsset camera;
        late LocalAsset chat;

        setUp(() {
          asset = owned(localId: 'camera');
          camera = LocalAssetFactory.create(id: 'camera').copyWith(checksum: asset.checksum);
          chat = LocalAssetFactory.create(id: 'chat').copyWith(checksum: asset.checksum);
          when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['camera', 'chat']);
          when(
            () => assetService.getFiles(['camera', 'chat']),
          ).thenAnswer((_) async => [(asset: camera, folder: 'Camera'), (asset: chat, folder: 'WhatsApp Images')]);
        });

        testWidgets('asks once, names the folders, and Undo brings back all of them', (tester) async {
          when(() => cleanupService.deleteLocalAssets(['camera', 'chat'])).thenAnswer((_) async => 2);

          await pumpDelete(tester, {asset});
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.textContaining('Camera, WhatsApp Images'), findsOneWidget);
          await respondToDialog(tester, confirm: true);

          verifyInOrder([
            () => context.service.phoneFiles.readLike([asset]),
            () => cleanupService.deleteLocalAssets(['camera', 'chat']),
            () => assetService.trash([asset.id]),
          ]);
          await tester.tap(find.text('Undo'));
          await tester.pumpAndSettle();
          verifyInOrder([
            () => assetService.restoreTrash([asset.id]),
            () => cleanupService.restoreLocalAssets([camera, chat]),
          ]);
        });

        testWidgets('after a no nothing goes', (tester) async {
          await pumpDelete(tester, {asset});
          await respondToDialog(tester, confirm: false);

          verifyNever(() => cleanupService.deleteLocalAssets(any()));
          verifyNever(() => assetService.trash(any()));
        });

        testWidgets('while a file stays on the phone the one in Drime stays, too', (tester) async {
          final other = owned();
          when(() => assetService.getPhoneFiles([asset, other])).thenAnswer((_) async => ['camera', 'chat']);
          when(() => cleanupService.deleteLocalAssets(['camera', 'chat'])).thenAnswer((_) async {
            when(() => assetService.getPhoneFiles(any())).thenAnswer((_) async => ['chat']);
            return 1;
          });

          await pumpDelete(tester, {asset, other});
          await respondToDialog(tester, confirm: true);

          verify(() => assetService.trash([other.id])).called(1);
          expect(
            find.textContaining(StaticTranslations.instance.delete_stays(count: 1, folders: 'WhatsApp Images')),
            findsOneWidget,
          );
        });
      });

      testWidgets('a hidden photo that is still on the phone leaves as Hide does it, not into its trash', (
        tester,
      ) async {
        final asset = owned(visibility: .locked);
        final file = LocalAssetFactory.create(id: 'file').copyWith(checksum: asset.checksum);
        when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['file']);
        when(() => assetService.getFiles(['file'])).thenAnswer((_) async => [(asset: file, folder: 'Camera')]);
        when(context.service.cleanup.removeStoredInDrime).thenAnswer((_) async => (deleted: 1, kept: 0));

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verifyInOrder([
          () => cleanupService.removeStoredInDrime(
            ['file'],
            trash: false,
            progress: any(named: 'progress'),
            isCancelled: any(named: 'isCancelled'),
          ),
          () => cleanupService.hideSmallCopies([asset.id]),
          () => assetService.trash([asset.id]),
        ]);
        verifyNever(() => cleanupService.deleteLocalAssets(any()));
      });

      testWidgets('takes the small copy of a photo that left the phone before, and Undo brings it back', (
        tester,
      ) async {
        final asset = owned();

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verifyInOrder([
          () => assetService.trash([asset.id]),
          () => cleanupService.trashSmallCopies([asset.id]),
        ]);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        verifyInOrder([
          () => assetService.restoreTrash([asset.id]),
          () => cleanupService.restoreSmallCopies([asset.id]),
        ]);
      });

      testWidgets('a small copy that Android asks about: after a no both stay', (tester) async {
        final asset = owned();
        when(context.service.cleanup.foreignSmallCopies).thenAnswer((_) async => ['copy']);

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verify(() => cleanupService.deleteLocalAssets(['copy'])).called(1);
        verifyNever(() => assetService.trash(any()));
        verifyNever(context.service.cleanup.trashSmallCopies);
      });

      testWidgets('says that a small copy is still on the phone', (tester) async {
        final asset = owned();
        when(context.service.cleanup.trashSmallCopies).thenAnswer((_) async => {asset.id});

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        expect(find.textContaining(StaticTranslations.instance.small_copies_stay(count: 1)), findsOneWidget);
      });

      testWidgets('does not trash a merged asset when the MANAGE_MEDIA prompt is cancelled', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.hasManageMediaPermission).thenAnswer((_) async => true);
        final asset = owned(localId: 'local');

        await pumpDelete(tester, {asset});
        await respondToDialog(tester, confirm: false);

        verifyNever(() => cleanupService.deleteLocalAssets(any()));
        verifyNever(() => assetService.trash(any()));
        verifyNever(() => assetService.delete(any()));
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('does not trash a merged asset when the Android system prompt is cancelled', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.getAndroidSdkVersion).thenAnswer((_) async => 30);
        when(() => cleanupService.deleteLocalAssets(['local'])).thenAnswer((_) async => 0);
        final asset = owned(localId: 'local');

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verify(() => cleanupService.deleteLocalAssets(['local'])).called(1);
        verifyNever(() => assetService.trash(any()));
        verifyNever(() => assetService.delete(any()));
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('finishes trashing when the action context is disposed during local cleanup', (tester) async {
        final asset = owned(localId: 'local');
        final cleanupResult = Completer<int>();
        when(() => cleanupService.deleteLocalAssets(['local'])).thenAnswer((_) => cleanupResult.future);
        var showAction = true;
        late StateSetter updateHost;

        await tester.pumpTestWidget(
          context,
          StatefulBuilder(
            builder: (_, setState) {
              updateHost = setState;
              return showAction
                  ? const ActionIconButton(action: DeleteAction(source: .timeline))
                  : const SizedBox.shrink();
            },
          ),
          overrides: context.selected({asset}),
        );

        await tester.tap(find.byType(ImmichIconButton));
        await tester.pump();
        updateHost(() => showAction = false);
        await tester.pump();
        cleanupResult.complete(1);
        await tester.pumpAndSettle();

        verify(() => assetService.trash([asset.id])).called(1);
      });

      testWidgets('says it when the phone is done and Drime is not, and a second try finishes it', (tester) async {
        final asset = owned(localId: 'local');
        when(() => cleanupService.deleteLocalAssets(['local'])).thenAnswer((_) async => 1);
        when(() => assetService.trash([asset.id])).thenThrow(const DrimeException(0, 'Drime can’t be reached.'));

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();
        expect(find.textContaining(StaticTranslations.instance.delete_half(count: 1)), findsOneWidget);

        when(() => assetService.getFiles(['local'])).thenAnswer((_) async => const []);
        when(() => assetService.trash([asset.id])).thenAnswer((_) async {});
        await tester.tap(find.byType(ImmichIconButton));
        await tester.pumpAndSettle();
        verify(() => cleanupService.deleteLocalAssets(['local'])).called(1);
        verify(() => assetService.trash([asset.id])).called(2);
      });

      testWidgets('offers an undo that restores the trashed assets', (tester) async {
        final asset = owned();

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();
        await tester.tap(find.text('Undo'));
        await tester.pump();

        verify(() => assetService.restoreTrash([asset.id])).called(1);
      });
    });

    testWidgets('a hidden photo that Drime does not have yet goes for good, after a warning', (tester) async {
      final asset = LocalAssetFactory.create();
      when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => [asset.id, 'twin']);
      when(() => cleanupService.deleteLocalAssets(any(), trash: false)).thenAnswer((_) async => 2);
      await tester.pumpTestAction(
        context,
        const DeleteAction(source: .timeline),
        overrides: [
          ...context.selected({asset}),
          inLockedViewProvider.overrideWithValue(true),
        ],
      );
      await tester.pumpUntilFound(find.text(StaticTranslations.instance.delete_hidden_here(count: 1)));
      await tester.tap(find.text(StaticTranslations.instance.delete_permanently));
      await tester.pumpAndSettle();

      verify(() => cleanupService.deleteLocalAssets([asset.id, 'twin'], trash: false)).called(1);
      verify(() => assetService.markHidden([asset], isHidden: false)).called(1);
      verifyNever(() => assetService.trash(any()));
    });

    testWidgets('hidden photos go together, those in Drime and those that are only here', (tester) async {
      final here = LocalAssetFactory.create();
      final inDrime = owned(visibility: .locked);
      when(() => assetService.getPhoneFiles([here])).thenAnswer((_) async => [here.id]);
      when(() => cleanupService.deleteLocalAssets(any(), trash: false)).thenAnswer((_) async {
        // (Android asks: the app is not in front while it does)
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        return 1;
      });
      await tester.pumpTestAction(
        context,
        const DeleteAction(source: .timeline),
        overrides: [
          ...context.selected({here, inDrime}),
          inLockedViewProvider.overrideWithValue(true),
        ],
      );
      await tester.pumpUntilFound(find.text(StaticTranslations.instance.delete_hidden_here(count: 1)));
      await tester.tap(find.text(StaticTranslations.instance.delete_permanently));
      await tester.pumpAndSettle();

      verify(() => cleanupService.deleteLocalAssets([here.id], trash: false)).called(1);
      verify(() => assetService.trash([inDrime.id])).called(1);
    });

    group('permanent', () {
      testWidgets('permanently deletes when the trash feature is disabled', (tester) async {
        final asset = owned();

        await pumpDelete(tester, {asset}, trashEnabled: false);
        await respondToDialog(tester, confirm: true);

        verify(() => assetService.delete([asset.id])).called(1);
        verifyNever(() => assetService.trash(any()));
      });

      testWidgets('offers no undo for a permanent delete', (tester) async {
        await pumpDelete(tester, {owned()}, trashEnabled: false);
        await respondToDialog(tester, confirm: true);
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text('Undo'), findsNothing);
      });

      testWidgets('permanently deletes a merged asset and removes its device copy', (tester) async {
        final asset = owned(localId: 'local');

        await pumpDelete(tester, {asset}, trashEnabled: false);
        await respondToDialog(tester, confirm: true);

        verify(() => assetService.delete([asset.id])).called(1);
        verify(() => cleanupService.deleteLocalAssets(['local'])).called(1);
      });

      testWidgets('permanently deletes already trashed assets even with trash enabled', (tester) async {
        final asset = owned(deletedAt: DateTime(2024));
        // back on the phone since, for example from its own trash
        when(() => assetService.getPhoneFiles([asset])).thenAnswer((_) async => ['back']);

        await pumpDelete(tester, {asset});
        await respondToDialog(tester, confirm: true);

        verify(() => assetService.delete([asset.id])).called(1);
        verifyNever(() => assetService.trash(any()));
        verifyNever(() => cleanupService.deleteLocalAssets(any()));
      });

      testWidgets('moves locked folder assets to the trash first', (tester) async {
        final asset = owned(visibility: .locked);

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verify(() => assetService.trash([asset.id])).called(1);
        verifyNever(() => assetService.delete(any()));
      });

      testWidgets('does nothing when the confirmation is cancelled', (tester) async {
        final asset = owned(deletedAt: DateTime(2024), localId: 'local');

        await pumpDelete(tester, {asset});
        await respondToDialog(tester, confirm: false);

        verifyNever(() => assetService.delete(any()));
        verifyNever(() => cleanupService.deleteLocalAssets(any()));
      });
    });

    group('local only', () {
      testWidgets('removes the device copy with no remote call', (tester) async {
        final asset = LocalAssetFactory.create();

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        verify(() => cleanupService.deleteLocalAssets([asset.id])).called(1);
        verifyNever(() => assetService.trash(any()));
        verifyNever(() => assetService.delete(any()));
      });

      testWidgets('is labelled trash', (tester) async {
        await tester.pumpTestWidget(
          context,
          const ActionButton(action: DeleteAction(source: .timeline)),
          overrides: context.selected({LocalAssetFactory.create()}),
        );

        expect(find.text(StaticTranslations.instance.trash), findsOneWidget);
        expect(find.text(StaticTranslations.instance.delete), findsNothing);
      });
    });

    group('prompt handling', () {
      testWidgets('permanent delete shows a single app dialog', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.getAndroidSdkVersion).thenAnswer((_) async => 28);
        final asset = owned(localId: 'local');

        await pumpDelete(tester, {asset}, trashEnabled: false);
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text(StaticTranslations.instance.delete_dialog_title), findsOneWidget);
        await tester.tap(find.byType(TextButton).at(1));
        await tester.pumpAndSettle();

        expect(find.byType(ConfirmDialog), findsNothing);
        verify(() => assetService.delete([asset.id])).called(1);
        verify(() => cleanupService.deleteLocalAssets(['local'])).called(1);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('local only delete on Android with MANAGE_MEDIA shows the prompt', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.hasManageMediaPermission).thenAnswer((_) async => true);
        final asset = LocalAssetFactory.create();

        await pumpDelete(tester, {asset});
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text(StaticTranslations.instance.move_to_device_trash), findsOneWidget);
        await tester.tap(find.byType(TextButton).at(1)); // confirm
        await tester.pumpAndSettle();

        verify(() => cleanupService.deleteLocalAssets([asset.id])).called(1);
        // Has to be cleared inside the body; the framework asserts on it before tearDown runs.
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('local only delete on Android with MANAGE_MEDIA deletes nothing when cancelled', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.hasManageMediaPermission).thenAnswer((_) async => true);
        final asset = LocalAssetFactory.create();

        await pumpDelete(tester, {asset});
        await respondToDialog(tester, confirm: false);

        verifyNever(() => cleanupService.deleteLocalAssets(any()));
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('local only delete on Android 30 shows no Flutter prompt', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.getAndroidSdkVersion).thenAnswer((_) async => 30);
        final asset = LocalAssetFactory.create();

        await pumpDelete(tester, {asset});
        await tester.pumpAndSettle();

        expect(find.byType(ConfirmDialog), findsNothing);
        verify(() => cleanupService.deleteLocalAssets([asset.id])).called(1);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('backed up device copy below API 30 shows the delete prompt, not the backup warning', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.getAndroidSdkVersion).thenAnswer((_) async => 28);
        final asset = LocalAssetFactory.create(remoteId: 'remote');

        await pumpDelete(tester, {asset});
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(StaticTranslations.instance.delete_dialog_alert_local), findsOneWidget);
        await respondToDialog(tester, confirm: true);

        verify(() => cleanupService.deleteLocalAssets([asset.id])).called(1);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('mixed selection below API 30 warns about the local only asset', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        when(context.repository.permission.getAndroidSdkVersion).thenAnswer((_) async => 28);
        final backedUp = owned(localId: 'local');
        final localOnly = LocalAssetFactory.create();
        when(() => cleanupService.deleteLocalAssets(['local', localOnly.id])).thenAnswer((_) async => 2);

        await pumpDelete(tester, {backedUp, localOnly});
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(StaticTranslations.instance.delete_dialog_alert_local_non_backed_up), findsOneWidget);
        await respondToDialog(tester, confirm: true);

        verify(() => assetService.trash([backedUp.id])).called(1);
        verify(() => cleanupService.deleteLocalAssets(['local', localOnly.id])).called(1);
        debugDefaultTargetPlatformOverride = null;
      });
    });

    for (final (hasRight, isSwitchedOn) in [(false, false), (false, true), (true, false), (true, true)]) {
      for (final isBackedUp in [true, false]) {
        testWidgets('right to manage media: $hasRight, switch: $isSwitchedOn, backed up: $isBackedUp', (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          await StoreService.I.put(StoreKey.deleteWithoutAsking, isSwitchedOn);
          when(context.repository.permission.hasManageMediaPermission).thenAnswer((_) async => hasRight);
          final asset = LocalAssetFactory.create(remoteId: isBackedUp ? 'remote' : null);

          await pumpDelete(tester, {asset});
          await tester.pump(const Duration(milliseconds: 300));

          // without the right Android asks by itself, whatever the switch says
          expect(find.byType(ConfirmDialog), hasRight ? findsOneWidget : findsNothing);
          if (hasRight) {
            final warning = StaticTranslations.instance.delete_trash_alert_local_non_backed_up;
            expect(find.text(warning), isBackedUp ? findsNothing : findsOneWidget);
            await respondToDialog(tester, confirm: false);
            verifyNever(() => cleanupService.deleteLocalAssets(any()));
          }
          await StoreService.I.put(StoreKey.deleteWithoutAsking, false);
          debugDefaultTargetPlatformOverride = null;
        });
      }
    }

    testWidgets('is hidden when nothing can be deleted', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: DeleteAction(source: .timeline)),
        overrides: context.selected({RemoteAssetFactory.create()}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });
  });

  group('CleanupLocalAction', () {
    // Never without Drime's word for each file
    List<String> removed() =>
        verify(
              () => cleanupService.removeStoredInDrime(
                captureAny(),
                uploaded: any(named: 'uploaded'),
                progress: any(named: 'progress'),
                isCancelled: any(named: 'isCancelled'),
                // into the phone's trash, which is the default; Hide's way is looked at on its own
                trash: true,
                leaveCopies: true,
              ),
            ).captured.single
            as List<String>;

    testWidgets('deletes only backed up device copies', (tester) async {
      final backedUp = LocalAssetFactory.create(remoteId: 'remote');
      final localOnly = LocalAssetFactory.create();

      await tester.pumpTestAction(
        context,
        const CleanupLocalAction(source: .timeline),
        overrides: context.selected({backedUp, localOnly}),
      );
      await tester.pumpAndSettle();

      expect(removed(), [backedUp.id]);
      verifyNever(() => cleanupService.deleteLocalAssets(any()));
    });

    testWidgets('a hidden photo goes without a small copy, and not into the trash of the phone', (tester) async {
      await tester.pumpTestAction(
        context,
        const CleanupLocalAction(source: .timeline),
        overrides: context.selected({owned(localId: 'open'), owned(localId: 'hidden', visibility: .locked)}),
      );
      await tester.pumpAndSettle();

      expect(removed(), ['open']);
      verify(
        () => cleanupService.removeStoredInDrime(
          ['hidden'],
          uploaded: any(named: 'uploaded'),
          progress: any(named: 'progress'),
          isCancelled: any(named: 'isCancelled'),
          trash: false,
        ),
      ).called(1);
    });

    testWidgets('is hidden when no backed up assets are selected', (tester) async {
      await tester.pumpTestWidget(
        context,
        const ActionIconButton(action: CleanupLocalAction(source: .timeline)),
        overrides: context.selected({LocalAssetFactory.create()}),
      );

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('asks before deleting on Android below API 30', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      when(context.repository.permission.getAndroidSdkVersion).thenAnswer((_) async => 28);
      final asset = LocalAssetFactory.create(remoteId: 'remote');

      await tester.pumpTestAction(
        context,
        const CleanupLocalAction(source: .timeline),
        overrides: context.selected({asset}),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(StaticTranslations.instance.delete_dialog_alert_local), findsOneWidget);
      await respondToDialog(tester, confirm: true);

      expect(removed(), [asset.id]);
      verifyNever(() => cleanupService.deleteLocalAssets(any()));
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
