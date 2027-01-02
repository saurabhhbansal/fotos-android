import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/platform/view_intent_api.g.dart';
import 'package:immich_mobile/presentation/pages/edit/edit.page.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_file_path.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_handler.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_pending.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/view_intent.service.dart';
import 'package:immich_mobile/services/view_intent_asset_resolver.service.dart';
import 'package:logging/logging.dart';

class AndroidViewIntentHandler implements ViewIntentHandler {
  final Ref _ref;
  final ViewIntentService _viewIntentService;
  final ViewIntentAssetResolver _viewIntentAssetResolver;
  final AppRouter _router;
  static final Logger _logger = Logger('ViewIntentHandler');

  AndroidViewIntentHandler(Ref ref)
    : _ref = ref,
      _viewIntentService = ref.read(viewIntentServiceProvider),
      _viewIntentAssetResolver = ref.read(viewIntentAssetResolverProvider),
      _router = ref.watch(appRouterProvider);

  @override
  void init() {
    // Covers cold start from a view intent before the first lifecycle "resumed".
    unawaited(onAppResumed());
  }

  @override
  Future<void> onAppResumed() => _checkForViewIntent();

  @override
  Future<void> flushDeferredViewIntent() => _flushPending();

  Future<void> _checkForViewIntent() async {
    final attachment = await _viewIntentService.consumeViewIntent();
    if (attachment != null) {
      await handle(attachment);
      return;
    }

    if (_ref.read(viewIntentPendingProvider) == null) {
      await _viewIntentService.cleanupStaleTempFiles();
    }
  }

  Future<void> _flushPending() async {
    final pendingAttachment = _ref.read(viewIntentPendingProvider.notifier).takeIfFresh();
    _logger.info('flushPending, pendingAttachment:$pendingAttachment');
    if (pendingAttachment != null) {
      await handle(pendingAttachment);
    }
  }

  @override
  Future<void> handle(ViewIntentPayload attachment) async {
    _logger.info(
      'handle attachment, mimeType:${attachment.mimeType}, localAssetId=${attachment.localAssetId}, isAuthenticated:${_ref.read(authProvider).isAuthenticated}',
    );

    if (!_ref.read(authProvider).isAuthenticated) {
      _ref.read(viewIntentPendingProvider.notifier).defer(attachment);
      return;
    }

    if (!await _mayLeaveEditor()) {
      if (attachment.path case final path?) {
        await _viewIntentService.cleanupTempFile(path);
      }
      return;
    }

    final ViewIntentResolvedAsset resolvedAsset;
    try {
      resolvedAsset = await _viewIntentAssetResolver.resolve(attachment);
    } catch (error, stack) {
      _logger.warning('A file of another app could not be opened', error, stack);
      _ref.read(toastServiceProvider).error(StaticTranslations.instance.viewed_file_unreadable);
      return;
    }
    _logger.fine('resolved view intent asset: ${resolvedAsset.asset}');
    await _openAssetViewer(
      resolvedAsset.asset,
      resolvedAsset.timelineService,
      viewIntentFilePath: resolvedAsset.viewIntentFilePath,
    );
  }

  bool _isOpen(String route) => _router.stack.any((page) => page.name == route);

  /// The editor lies on the viewer, which makes room for the new photo. What is being saved is waited for, and what is not
  /// saved only goes with the person's word.
  Future<bool> _mayLeaveEditor() async {
    if (!_isOpen(EditImageRoute.name)) {
      return true;
    }
    if (_ref.read(editorStateProvider).isApplyingEdits) {
      final done = Completer<void>();
      final saving = _ref.listen(editorStateProvider.select((state) => state.isApplyingEdits), (_, isApplying) {
        if (!isApplying && !done.isCompleted) {
          done.complete();
        }
      });
      await done.future;
      saving.close();
    }
    final context = _router.navigatorKey.currentContext;
    return !_isOpen(EditImageRoute.name) ||
        !_ref.read(editorStateProvider).hasUnsavedEdits ||
        context != null && context.mounted && await confirmDiscardEdits(context);
  }

  Future<void> _openAssetViewer(BaseAsset asset, TimelineService timelineService, {String? viewIntentFilePath}) async {
    _closeViewer();
    final notifier = _ref.read(assetViewerProvider.notifier);
    notifier.reset();
    if (asset.isVideo) {
      notifier.setControls(false);
    }
    notifier.setAsset(asset);

    if (viewIntentFilePath != null) {
      _ref.read(viewIntentFilePathProvider.notifier).setPath(viewIntentFilePath);
      unawaited(_viewIntentService.setManagedTempFilePath(viewIntentFilePath));
    } else {
      _ref.read(viewIntentFilePathProvider.notifier).clear();
      unawaited(_viewIntentService.cleanupManagedTempFile());
    }

    final viewer = AssetViewerRoute(key: UniqueKey(), initialIndex: 0, timelineService: timelineService);
    if (_router.stack.every((page) => page.name == SplashScreenRoute.name)) {
      // the app has just started
      await _router.replaceAll([const TabShellRoute(), viewer]);
    } else {
      // on top: whatever somebody was doing is still there when they come back
      unawaited(_router.push(viewer));
    }
  }

  /// There is one viewer at a time, as all of them share what they show ([assetViewerProvider]). The locked folder and the
  /// trash close as well: what another app shows has nothing to do with them.
  void _closeViewer() {
    const closing = {AssetViewerRoute.name, LockedFolderRoute.name, TrashRoute.name};
    final pages = _router.stack;
    final first = pages.indexWhere((page) => closing.contains(page.name));
    if (first > 0) {
      // (a text that is being written is saved when it loses the keyboard)
      FocusManager.instance.primaryFocus?.unfocus();
      final below = pages[first - 1];
      _router.popUntil((route) => identical(route.settings, below));
    }
  }
}
