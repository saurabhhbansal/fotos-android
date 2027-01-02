import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/presentation/actions/remove_from_phone.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/providers/routes.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:immich_mobile/services/toast.service.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:logging/logging.dart';

/// `hiddenHere`: photos of the locked folder that Drime does not have yet
typedef _State = ({
  List<String> localIds,
  List<LocalAsset> hiddenHere,
  List<RemoteAsset> remote,
  bool trash,
  bool isLocalOnly,
});

final _stateProvider = Provider.family.autoDispose<_State?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source));
  final authUserId = ref.watch(authUserProvider).id;

  final isLocked = ref.watch(inLockedViewProvider);
  final localIds = <String>[];
  final hiddenHere = <LocalAsset>[];
  final ownedRemote = <RemoteAsset>[];
  for (final asset in assets) {
    if (isLocked && asset is LocalAsset) {
      hiddenHere.add(asset);
    } else if (asset.localId case final localId?) {
      localIds.add(localId);
    }
    if (asset case final RemoteAsset remote when remote.ownerId == authUserId) {
      ownedRemote.add(remote);
    }
  }

  if (localIds.isEmpty && ownedRemote.isEmpty && hiddenHere.isEmpty) {
    return null;
  }

  final trashEnabled = ref.watch(serverInfoProvider.select((state) => state.serverFeatures.trash));
  // Only what is already in the trash is deleted outright. Drime moves everything else there first, the locked folder too.
  final trash = ownedRemote.isEmpty || (trashEnabled && !ownedRemote.every((asset) => asset.isTrashed));
  final isLocalOnly = assets.any((asset) => asset.isLocalOnly);

  return (localIds: localIds, hiddenHere: hiddenHere, remote: ownedRemote, trash: trash, isLocalOnly: isLocalOnly);
}, dependencies: [assetsActionProvider]);

class DeleteAction extends AssetActionBuilder {
  const DeleteAction({required super.source});

  static final Logger _log = Logger('DeleteAction');

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final trash = ref.watch(_stateProvider(source).select((state) => state?.trash));
    if (trash == null) {
      return null;
    }

    return .new(
      icon: Icons.delete_outline,
      label: trash ? context.t.trash : context.t.delete,
      onAction: () => _delete(context, ref),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final state = ref.read(_stateProvider(source));
    if (state == null) {
      return;
    }

    final (localIds: known, :hiddenHere, :remote, :trash, :isLocalOnly) = state;
    final remoteIds = remote.map((asset) => asset.id).toList(growable: false);
    final assetService = ref.read(assetServiceProvider);
    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));

    try {
      if (hiddenHere.isNotEmpty) {
        final count = await _deleteHiddenHere(context, ref, hiddenHere);
        if (count == 0 || !context.mounted) {
          return;
        }
        if (remote.isEmpty) {
          toastService.success(context.t.cleanup_deleted_assets(count: count));
          clearSelection();
          return;
        }
      }
      if (remoteIds.isNotEmpty && DrimeService.isRunning) {
        // before anything leaves the phone
        await DrimeService.instance.checkKnown(remoteIds);
      }
      // What is already in the trash went from the phone back then: a file that is here now was put here on purpose.
      final open = remote.where((asset) => !asset.isTrashed).toList(growable: false);
      if (open.isNotEmpty) {
        await ref.read(phoneFilesProvider).readLike(open);
      }
      final files = open.isEmpty ? const <String>[] : await assetService.getPhoneFiles(open);
      final localIds = {...known, ...files}.toList(growable: false);
      if (!context.mounted) {
        return;
      }

      final String? message;
      // Only trashing is reversible; a permanent delete and a device cleanup are not.
      ToastOption? undo;
      if (remoteIds.isEmpty) {
        message = await _removeLocalAssets(context, ref, localIds, isLocalOnly: isLocalOnly);
      } else if (trash) {
        final done = await _moveToTrash(context, ref, remote, localIds, isLocalOnly: isLocalOnly);
        message = done?.message;
        undo = done?.undo;
      } else {
        message = await _deletePermanently(context, ref, remoteIds, localIds);
      }

      if (message == null) {
        return;
      }

      toastService.success(message, toast: undo);
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to delete assets");
    }
  }

  /// Not into the phone's trash, which everybody who holds the phone can open. So the person is told that it is for good.
  Future<int> _deleteHiddenHere(BuildContext context, WidgetRef ref, List<LocalAsset> assets) async {
    final assetService = ref.read(assetServiceProvider);
    final cleanupService = ref.read(cleanupServiceProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: context.t.delete_dialog_title,
        content: context.t.delete_hidden_here(count: assets.length),
        ok: context.t.delete_permanently,
      ),
    );
    if (confirmed != true) {
      return 0;
    }
    final files = await assetService.getPhoneFiles(assets);
    final count = await cleanupService.deleteLocalAssets(files, trash: false);
    if (count == files.length) {
      await assetService.markHidden(assets, isHidden: false);
    }
    return count;
  }

  Future<String?> _removeLocalAssets(
    BuildContext context,
    WidgetRef ref,
    List<String> localIds, {
    required bool isLocalOnly,
  }) async {
    final count = await _cleanupLocalAssets(context, ref, localIds, isLocalOnly: isLocalOnly);
    if (count <= 0 || !context.mounted) {
      return null;
    }

    return context.t.cleanup_deleted_assets(count: count);
  }

  /// All files of a photo go together: those on the phone, and the one in Drime. What stays on the phone stays in Drime,
  /// too, or it would have no backup any more.
  Future<({String message, ToastOption? undo})?> _moveToTrash(
    BuildContext context,
    WidgetRef ref,
    List<RemoteAsset> remote,
    List<String> localIds, {
    required bool isLocalOnly,
  }) async {
    final assetService = ref.read(assetServiceProvider);
    final cleanupService = ref.read(cleanupServiceProvider);
    final toastService = ref.read(toastServiceProvider);
    final sync = ref.read(backgroundSyncProvider);
    final locked = {
      for (final asset in remote)
        if (asset.isLocked) asset.id,
    };

    final files = localIds.isEmpty ? const <PhoneFile>[] : await assetService.getFiles(localIds);
    // (without those that are gone since they were chosen, as after a Delete that Drime did not confirm)
    final present = [for (final file in files) file.asset.id];
    bool isOf(PhoneFile file, RemoteAsset asset) =>
        file.asset.id == asset.localId || file.asset.checksum != null && file.asset.checksum == asset.checksum;
    final copied = [
      for (final asset in remote)
        if (files.where((file) => isOf(file, asset)).toList() case final copies when copies.length > 1) copies,
    ];
    if (!context.mounted) {
      return null;
    }
    if (copied.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: context.t.delete_all_copies,
          content: context.t.delete_all_copies_description(
            count: copied.length,
            folders: _foldersOf(copied.expand((copies) => copies)),
          ),
          ok: context.t.delete_all_copies,
        ),
      );
      if (confirmed != true || !context.mounted) {
        return null;
      }
    }

    // Everybody who holds the phone can look into its trash: hidden photos leave as Hide does it.
    final hidden = {
      for (final asset in remote.where((asset) => locked.contains(asset.id)))
        for (final file in files)
          if (isOf(file, asset)) file.asset.id,
    };
    final open = present.where((id) => !hidden.contains(id)).toList();
    // small copies that Android has to ask about join its question about the photos
    final openRemoteIds = [
      for (final asset in remote)
        if (!locked.contains(asset.id)) asset.id,
    ];
    final foreignCopies = await cleanupService.foreignSmallCopies(openRemoteIds);
    final onPhone = [...open, ...foreignCopies];
    if (!context.mounted) {
      return null;
    }
    // (the action can be gone from the screen when everything is done)
    final t = context.t;

    var isAllGone = true;
    if (onPhone.isNotEmpty) {
      final count = await _cleanupLocalAssets(
        context,
        ref,
        onPhone,
        isLocalOnly: isLocalOnly,
        requestCustomPrompt: copied.isEmpty,
      );
      if (count <= 0) {
        return null;
      }
      isAllGone = count >= onPhone.length;
    }
    if (hidden.isNotEmpty) {
      try {
        final (:deleted, kept: _) = context.mounted
            ? await removeFromPhone(context, ref, hidden.toList(), trash: false)
            : await cleanupService.removeStoredInDrime(hidden.toList(), trash: false);
        isAllGone = isAllGone && deleted >= hidden.length;
      } on DrimeException {
        if (onPhone.isEmpty) {
          rethrow;
        }
        isAllGone = false;
      }
    }

    final left = isAllGone
        ? const <String>{}
        : {
            ...await assetService.getPhoneFiles(remote.where((asset) => !asset.isTrashed)),
          }.intersection(localIds.toSet());
    final leftFiles = files.where((file) => left.contains(file.asset.id)).toList();
    final staying = {
      for (final asset in remote)
        if (left.contains(asset.localId) || leftFiles.any((file) => isOf(file, asset))) asset.id,
    };
    final going = [
      for (final asset in remote)
        if (!staying.contains(asset.id)) asset.id,
    ];
    final openGoing = going.where((id) => !locked.contains(id)).toList();
    final lockedGoing = going.where(locked.contains).toList();
    final stays = staying.isEmpty ? null : t.delete_stays(count: staying.length, folders: _foldersOf(leftFiles));
    if (going.isEmpty) {
      return (message: stays!, undo: null);
    }

    // (while Drime still has the photo: they go for good)
    final lockedCopies = lockedGoing.isEmpty ? const <String>{} : await cleanupService.hideSmallCopies(lockedGoing);
    try {
      await assetService.trash(going);
    } catch (error, stack) {
      final gone = localIds.where((id) => !left.contains(id)).length;
      if (gone == 0) {
        rethrow;
      }
      // (it stays chosen, so that Delete can be tried again)
      _log.warning('Drime did not confirm the trash', error, stack);
      throw DrimeException(0, onPhone.isEmpty ? t.delete_half_hidden(count: gone) : t.delete_half(count: gone));
    }
    final copies = {...lockedCopies, if (openGoing.isNotEmpty) ...await cleanupService.trashSmallCopies(openGoing)};
    final inTrash = [
      for (final (:asset, folder: _) in files)
        if (!hidden.contains(asset.id) && !left.contains(asset.id)) asset,
    ];
    final undoFailed = t.undo_phone_failed;
    return (
      message: [
        t.trash_action_prompt(count: going.length),
        ?stays,
        if (copies.isNotEmpty) t.small_copies_stay(count: copies.length),
      ].join('. '),
      undo: ToastOption(
        onUndo: () async {
          await assetService.restoreTrash(going);
          await cleanupService.restoreSmallCopies(openGoing);
          if (inTrash.isEmpty && foreignCopies.isEmpty) {
            return;
          }
          if (!await cleanupService.restoreLocalAssets(inTrash, smallCopies: foreignCopies)) {
            toastService.error(undoFailed);
          }
          await sync.syncLocal();
        },
      ),
    );
  }

  static String _foldersOf(Iterable<PhoneFile> files) =>
      (files.map((file) => file.folder).nonNulls.toSet().toList()..sort()).join(', ');

  Future<String?> _deletePermanently(
    BuildContext context,
    WidgetRef ref,
    List<String> remoteIds,
    List<String> localIds,
  ) async {
    final assetService = ref.read(assetServiceProvider);
    final cleanupService = ref.read(cleanupServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: context.t.delete_dialog_title,
        content: localIds.isEmpty
            ? context.t.delete_dialog_alert_drime(count: remoteIds.length)
            : context.t.delete_dialog_alert_drime_and_phone(count: remoteIds.length),
        ok: context.t.delete_permanently,
      ),
    );
    if (confirmed != true || !context.mounted) {
      return null;
    }

    final message = context.t.delete_permanently_action_prompt(count: remoteIds.length);
    // Server first, so a failed request will not remove the local copy
    try {
      await assetService.delete(remoteIds);
    } catch (_) {
      // Drime's trash may have changed: the person chooses again from what is there now
      clearSelection();
      rethrow;
    }
    if (localIds.isNotEmpty && context.mounted) {
      await _cleanupLocalAssets(context, ref, localIds, requestCustomPrompt: false);
    }
    final copies = await cleanupService.trashSmallCopies(remoteIds);

    return context.mounted ? [message, ?smallCopiesStay(context, copies)].join('. ') : message;
  }
}

/// `hidden`: files of photos in the locked folder. They leave as Hide does it, without a small copy and not into the
/// phone's trash.
typedef _CleanupState = ({List<String> open, List<String> hidden});

final _cleanupStateProvider = Provider.family.autoDispose<_CleanupState?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source)).backedUp().where((asset) => asset.localId != null);
  final hidden = assets.where((asset) => asset is RemoteAsset && asset.isLocked).toSet();
  return assets.isEmpty
      ? null
      : (
          open: [
            for (final asset in assets)
              if (!hidden.contains(asset)) asset.localId!,
          ],
          hidden: [for (final asset in hidden) asset.localId!],
        );
}, dependencies: [assetsActionProvider]);

class CleanupLocalAction extends AssetActionBuilder {
  const CleanupLocalAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final isVisible = ref.watch(_cleanupStateProvider(source).select((state) => state != null));
    if (!isVisible) {
      return null;
    }

    return .new(
      icon: Icons.no_cell_outlined,
      label: context.t.control_bottom_app_bar_delete_from_local,
      onAction: () => _cleanup(context, ref),
    );
  }

  Future<void> _cleanup(BuildContext context, WidgetRef ref) async {
    final state = ref.read(_cleanupStateProvider(source));
    if (state == null) {
      return;
    }
    final (:open, :hidden) = state;

    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));

    try {
      if (!await _allowsDeletion(context, ref, requestCustomPrompt: true, isLocalOnly: false, isCompared: true) ||
          !context.mounted) {
        return;
      }

      var (:deleted, :kept) = open.isEmpty
          ? (deleted: 0, kept: 0)
          : await removeFromPhone(
              context,
              ref,
              open,
              smallCopies: ref.read(settingsProvider).appConfig.cleanup.smallCopies,
            );
      if (hidden.isNotEmpty && context.mounted) {
        final result = await removeFromPhone(context, ref, hidden, trash: false);
        (deleted, kept) = (deleted + result.deleted, kept + result.kept);
      }
      if (!context.mounted) {
        return;
      }
      if (kept > 0) {
        toastService.error(context.t.cleanup_kept_assets(count: kept));
      } else if (deleted > 0) {
        toastService.success(context.t.cleanup_deleted_assets(count: deleted));
      }
      if (deleted > 0) {
        clearSelection();
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to remove the device copies");
    }
  }
}

/// Removes the device copies of [assetIds], returning how many were deleted.
Future<int> _cleanupLocalAssets(
  BuildContext context,
  WidgetRef ref,
  List<String> assetIds, {
  bool requestCustomPrompt = true,
  bool isLocalOnly = false,
}) async {
  if (assetIds.isEmpty) {
    return 0;
  }

  final cleanupService = ref.read(cleanupServiceProvider);
  if (!await _allowsDeletion(context, ref, requestCustomPrompt: requestCustomPrompt, isLocalOnly: isLocalOnly)) {
    return 0;
  }

  return cleanupService.deleteLocalAssets(assetIds);
}

/// Before files leave the phone by hand there is a question, from Android or from Fotos. iOS always asks. Android from 11
/// on asks for the move to its trash, unless the app has the right to manage media (turned on in the settings, here or in
/// Android's): then only Fotos can ask. Older versions delete at once, without asking.
///
/// [isLocalOnly]: some of it is nowhere else. [isCompared]: each file is compared with its copy in Drime before it goes.
Future<bool> _allowsDeletion(
  BuildContext context,
  WidgetRef ref, {
  required bool requestCustomPrompt,
  required bool isLocalOnly,
  bool isCompared = false,
}) async {
  if (!requestCustomPrompt || !CurrentPlatform.isAndroid) {
    return true;
  }

  final permissions = ref.read(permissionRepositoryProvider);
  final isDeletedAtOnce = await permissions.getAndroidSdkVersion() < 30;
  // the right itself: the switch in the settings says what was asked for, not what Android granted
  final isSilent = isDeletedAtOnce || await permissions.hasManageMediaPermission();
  if (!isSilent) {
    return true;
  }
  if (!context.mounted) {
    return false;
  }

  final dialog = isDeletedAtOnce
      ? ConfirmDialog(
          title: context.t.delete_dialog_title,
          content: isLocalOnly
              ? context.t.delete_dialog_alert_local_non_backed_up
              : context.t.delete_dialog_alert_local,
          ok: isLocalOnly ? context.t.delete_local_dialog_ok_force : context.t.delete_permanently,
        )
      : ConfirmDialog(
          title: context.t.move_to_device_trash,
          content: isCompared
              ? context.t.free_up_space_description
              : isLocalOnly
              ? context.t.delete_trash_alert_local_non_backed_up
              : context.t.delete_trash_alert_local,
          ok: context.t.ok,
        );

  final confirmed = await showDialog<bool>(context: context, builder: (_) => dialog);
  return confirmed == true;
}
