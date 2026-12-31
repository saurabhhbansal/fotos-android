import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/presentation/actions/remove_from_phone.dart';
import 'package:immich_mobile/presentation/actions/upload.action.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:immich_mobile/services/toast.service.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:logging/logging.dart';

/// `toUpload`: photos that Drime does not have yet. They are backed up first, as the locked folder is in Drime.
typedef _State = ({bool shouldLock, List<RemoteAsset> assets, List<LocalAsset> toUpload});

final _stateProvider = Provider.family.autoDispose<_State?, ActionSource>((ref, source) {
  final assets = ref.watch(ownedAssetsActionProvider(source));
  final toUpload = ref.watch(assetsActionProvider(source)).backedUp(isBackedUp: false).local().toList(growable: false);
  if (assets.isEmpty && toUpload.isEmpty) {
    return null;
  }

  final shouldLock = toUpload.isNotEmpty || assets.locked(isLocked: false).isNotEmpty;
  return (
    shouldLock: shouldLock,
    assets: assets.locked(isLocked: !shouldLock).toList(growable: false),
    toUpload: toUpload,
  );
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
      onAction: () => _lock(context, ref),
    );
  }

  Future<void> _lock(BuildContext context, WidgetRef ref) async {
    final state = ref.read(_stateProvider(source));
    if (state == null) {
      return;
    }

    final (:shouldLock, :assets, :toUpload) = state;
    final assetService = ref.read(assetServiceProvider);
    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));

    final List<String> localIds;
    try {
      // Only locking has on-device copies to clean up; unlocking leaves the device alone.
      if (shouldLock) {
        await ref.read(phoneFilesProvider).readLike([...assets, ...toUpload]);
        localIds = await assetService.getPhoneFiles(assets);
      } else {
        localIds = const [];
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to look up the device copies");
      return;
    }
    if (!context.mounted) {
      return;
    }
    if (shouldLock && (localIds.isNotEmpty || toUpload.isNotEmpty)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: context.t.move_to_locked_folder,
          content: [
            // also where the backup is off
            if (toUpload.isNotEmpty) context.t.move_to_locked_folder_uploads,
            CurrentPlatform.isAndroid ? context.t.delete_dialog_alert_local : context.t.delete_dialog_alert_local_ios,
          ].join('\n\n'),
          ok: context.t.confirm,
        ),
      );
      if (confirmed != true || !context.mounted) {
        return;
      }
    }

    try {
      final uploaded = toUpload.isEmpty
          ? const <String, String>{}
          : await uploadAssets(context, ref, toUpload, showProgress: true);
      final targets = {...assets.map((asset) => asset.id), ...uploaded.values}.toList(growable: false);
      if (targets.isEmpty) {
        return;
      }

      await assetService.update(targets, visibility: .some(shouldLock ? .locked : .timeline));
      var keptCount = 0;
      // what was just sent can lie on the phone more than once, too
      final sent = {
        for (final asset in toUpload)
          if (uploaded[asset.id] case final remoteId?)
            for (final id in await assetService.getPhoneFiles([asset])) id: remoteId,
        ...uploaded,
      };
      final onPhone = {...localIds, ...sent.keys}.toList(growable: false);
      if (onPhone.isNotEmpty && context.mounted) {
        // A locked asset still sits in the device gallery. Not in the phone's trash either, so only after Drime has
        // confirmed its copy.
        try {
          final (:deleted, kept: _) = await removeFromPhone(context, ref, onPhone, uploaded: sent, trash: false);
          keptCount = onPhone.length - deleted;
        } on DrimeException catch (error, stack) {
          // they are hidden in the app all the same, and the message says that they are still on the phone
          _log.warning('Drime could not be asked', error, stack);
          keptCount = onPhone.length;
        }
        if (keptCount != 0) {
          _log.warning('$keptCount of ${onPhone.length} local copies stay');
        }
      }
      // of photos that left the phone before
      final copies = shouldLock ? await ref.read(cleanupServiceProvider).hideSmallCopies(targets) : const <String>{};
      if (keptCount > 0 || copies.isNotEmpty) {
        // the locked folder lists them and tries again, but not right now
        ref.read(hideFinisherProvider).value?.postpone();
      }
      if (!context.mounted) {
        return;
      }
      final message = shouldLock
          ? keptCount > 0
                ? context.t.move_to_lock_folder_partial_prompt(count: targets.length, files: keptCount)
                : context.t.move_to_lock_folder_action_prompt(count: targets.length)
          : context.t.remove_from_lock_folder_action_prompt(count: targets.length);
      // Unlocking is a sensitive action and requires an elevated session
      final toast = shouldLock
          ? null
          : ToastOption(onUndo: () => assetService.update(targets, visibility: const .some(.locked)));
      toastService.success([message, ?smallCopiesStay(context, copies)].join('. '), toast: toast);
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to update the locked folder for assets");
    }
  }
}
