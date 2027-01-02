import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/drime/hide_finisher.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/providers/routes.provider.dart';
import 'package:immich_mobile/services/toast.service.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:logging/logging.dart';

/// `here`: photos that Drime does not have yet. They are hidden at once like the others, and sent there after that, as the
/// locked folder is in Drime.
typedef _State = ({bool shouldLock, List<RemoteAsset> assets, List<LocalAsset> here});

final _stateProvider = Provider.family.autoDispose<_State?, ActionSource>((ref, source) {
  final assets = ref.watch(ownedAssetsActionProvider(source));
  final here = ref.watch(assetsActionProvider(source)).backedUp(isBackedUp: false).local().toList(growable: false);
  if (assets.isEmpty && here.isEmpty) {
    return null;
  }

  final shouldLock = !ref.watch(inLockedViewProvider) && (here.isNotEmpty || assets.locked(isLocked: false).isNotEmpty);
  return (shouldLock: shouldLock, assets: assets.locked(isLocked: !shouldLock).toList(growable: false), here: here);
}, dependencies: [ownedAssetsActionProvider, assetsActionProvider]);

class LockAction extends AssetActionBuilder {
  const LockAction({required super.source});

  static final Logger _log = Logger('LockAction');

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final shouldLock = ref.watch(_stateProvider(source).select((state) => state?.shouldLock));
    if (shouldLock == null) {
      return null;
    }

    return .new(
      icon: shouldLock ? Icons.lock_rounded : Icons.lock_open_rounded,
      label: shouldLock ? context.t.move_to_locked_folder : context.t.remove_from_locked_folder,
      onAction: () => shouldLock ? _hide(context, ref) : _unhide(context, ref),
    );
  }

  /// They are hidden in the app at once. That they leave the phone, after Drime has confirmed its copy, takes as long as
  /// it takes: the app can be used meanwhile, and what does not work now is tried again.
  Future<void> _hide(BuildContext context, WidgetRef ref) async {
    final state = ref.read(_stateProvider(source));
    if (state == null) {
      return;
    }
    final (shouldLock: _, :assets, :here) = state;
    final assetService = ref.read(assetServiceProvider);
    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));
    final phoneFiles = ref.read(phoneFilesProvider);
    final finisher = ref.read(hideFinisherProvider.future);
    final t = context.t;

    try {
      final known = await assetService.getPhoneFiles(assets);
      if (!context.mounted) {
        return;
      }
      if (known.isNotEmpty || here.isNotEmpty) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) => ConfirmDialog(
            title: context.t.move_to_locked_folder,
            content: [
              // also where the backup is off
              if (here.isNotEmpty) context.t.move_to_locked_folder_uploads,
              CurrentPlatform.isAndroid ? context.t.delete_dialog_alert_local : context.t.delete_dialog_alert_local_ios,
            ].join('\n\n'),
            ok: context.t.confirm,
          ),
        );
        if (confirmed != true) {
          return;
        }
      }

      final ids = assets.map((asset) => asset.id).toList(growable: false);
      await assetService.update(ids, visibility: const .some(.locked));
      var unread = 0;
      final hidden = <String>{};
      if (here.isNotEmpty) {
        await phoneFiles.read([
          for (final asset in here)
            if (asset.checksum == null) asset.id,
        ]);
        final files = await assetService.getFiles([for (final asset in here) asset.id]);
        hidden.addAll(await assetService.markHidden(files.map((file) => file.asset), isHidden: true));
        unread = here.length - hidden.length;
      }
      if (ids.isNotEmpty || hidden.isNotEmpty) {
        toastService.success(t.move_to_lock_folder_action_prompt(count: ids.length + hidden.length));
        clearSelection();
      }
      if (unread > 0) {
        toastService.error(t.hide_unread(count: unread));
      }
      if (ids.isNotEmpty || hidden.isNotEmpty) {
        unawaited(_finish(assetService, toastService, phoneFiles.readLike([...assets, ...here]), finisher, state, t));
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to update the locked folder for assets");
    }
  }

  static Future<void> _finish(
    AssetService assetService,
    ToastService toastService,
    Future<void> reading,
    Future<HideFinisher?> opening,
    _State state,
    Translations t,
  ) async {
    try {
      // each file with the same content, in all folders
      await reading;
      final files = {
        ...await assetService.getPhoneFiles([...state.assets, ...state.here]),
      };
      final remoteIds = {for (final asset in state.assets) asset.id};
      final finisher = await opening;
      final left = await finisher?.hide(files, remoteIds);
      if (left == null) {
        return;
      }
      if (left.files > 0 && finisher!.reasons.any((reason) => reason.trouble == .wifi)) {
        toastService.error(t.hide_waits_wifi(count: left.files));
      } else if (left.files > 0) {
        toastService.error(
          t.move_to_lock_folder_partial_prompt(count: state.assets.length + state.here.length, files: left.files),
        );
      } else if (left.copies > 0) {
        toastService.error(t.small_copies_stay(count: left.copies));
      }
    } catch (error, stack) {
      // they are hidden in the app all the same, and the locked folder says that they are still on the phone
      _log.warning('Hidden photos could not leave the phone', error, stack);
    }
  }

  Future<void> _unhide(BuildContext context, WidgetRef ref) async {
    final state = ref.read(_stateProvider(source));
    if (state == null) {
      return;
    }
    final (shouldLock: _, :assets, :here) = state;
    final assetService = ref.read(assetServiceProvider);
    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));
    final finisher = ref.read(hideFinisherProvider.future);
    final t = context.t;

    try {
      final ids = assets.map((asset) => asset.id).toList(growable: false);
      await assetService.update(ids, visibility: const .some(.timeline));
      if (here.isNotEmpty) {
        await assetService.markHidden(here, isHidden: false);
      }
      toastService.success(
        t.remove_from_lock_folder_action_prompt(count: ids.length + here.length),
        toast: ToastOption(
          onUndo: () async {
            await assetService.update(ids, visibility: const .some(.locked));
            if (here.isNotEmpty) {
              await assetService.markHidden(here, isHidden: true);
            }
            unawaited(_finish(assetService, toastService, Future.value(), finisher, state, t));
          },
        ),
      );
      clearSelection();
      unawaited(_putBack(finisher, toastService, t));
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to update the locked folder for assets");
    }
  }

  static Future<void> _putBack(Future<HideFinisher?> opening, ToastService toastService, Translations t) async {
    try {
      final left = await (await opening)?.putBack() ?? 0;
      if (left > 0) {
        toastService.error(t.unhide_later(count: left));
      }
    } catch (error, stack) {
      _log.warning('Photos could not come back to the phone', error, stack);
    }
  }
}
