import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';
import 'package:immich_mobile/presentation/widgets/images/image_provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:logging/logging.dart';

final _log = Logger('EditAssetAction');

final _stateProvider = Provider.family.autoDispose<RemoteAsset?, ActionSource>((ref, source) {
  final assets = ref.watch(ownedAssetsActionProvider(source));
  return assets.where((asset) => asset.isEditable).singleOrNull;
}, dependencies: [ownedAssetsActionProvider]);

class EditAssetAction extends AssetActionBuilder {
  const EditAssetAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    if (!ref.watch(_stateProvider(source).select((asset) => asset != null))) {
      return null;
    }

    return .new(icon: Icons.tune, label: context.t.edit, onAction: () => _edit(context, ref));
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final asset = ref.read(_stateProvider(source));
    if (asset == null) {
      return;
    }

    try {
      // TODO(shenlong): Move all EXIF and Apply Edits logic onto the Route
      final repository = ref.read(driftProvider).remoteAssetRepository;
      final (edit, exif) = await (DrimeService.instance.recipe(asset.id), repository.watchExif(asset.id).first).wait;
      if (exif == null || !context.mounted) {
        return;
      }
      if (edit.isUnknown && !await _mayReplace(context) || !context.mounted) {
        return;
      }

      ref.read(editorStateProvider.notifier).init(edit.recipe ?? const EditRecipe(), exif);
      unawaited(
        context.pushRoute(
          EditImageRoute(
            image: Image(image: getFullImageProvider(asset, edited: false)),
            applyEdits: (recipe) async {
              await applyEdits(ref, asset.id, recipe, replace: edit.isUnknown);
              if (context.mounted) {
                await _showInGallery(context, ref, asset, isEdited: !recipe.isNothing);
              }
            },
          ),
        ),
      );
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to open the editor for the asset");
    }
  }
}

/// The photo was edited with a later version of the app: saving here replaces that.
Future<bool> _mayReplace(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => ConfirmDialog(
        title: context.t.editor_newer_title,
        content: context.t.editor_newer_text,
        ok: context.t.editor_newer_replace,
      ),
    ) ??
    false;

/// Other apps show the photo of the gallery. What goes wrong here changes nothing about the edit itself, which is saved.
Future<void> _showInGallery(BuildContext context, WidgetRef ref, RemoteAsset asset, {required bool isEdited}) async {
  final toast = context.t.editor_gallery_unchanged;
  final toastService = ref.read(toastServiceProvider);
  try {
    final service = ref.read(cleanupServiceProvider);
    if (isEdited &&
        !ref.read(settingsProvider).appConfig.cleanup.editExplained &&
        (await ref.read(driftProvider).localAssetRepository.getIdsByChecksums([?asset.checksum])).isNotEmpty) {
      if (!context.mounted) {
        return;
      }
      final isFine = await showDialog<bool>(
        context: context,
        builder: (context) => ConfirmDialog(
          title: context.t.editor_gallery_title,
          content: context.t.editor_gallery_text,
          ok: context.t.continue$,
          cancel: context.t.editor_gallery_not_now,
        ),
      );
      if (isFine != true) {
        return;
      }
      await ref.read(settingsProvider).write(SettingsKey.cleanupEditExplained, true);
    }
    final isShown = isEdited ? await service.showEdited(asset) : await service.showOriginal(asset);
    if (isShown == false) {
      toastService.success(toast);
    }
    if (isShown != null) {
      await ref.read(backgroundSyncProvider).syncLocal();
    }
  } catch (error, stack) {
    _log.warning('The gallery still shows the photo as it was', error, stack);
    toastService.success(toast);
  }
}

@visibleForTesting
Future<void> applyEdits(WidgetRef ref, String remoteId, EditRecipe recipe, {bool replace = false}) async {
  await DrimeService.instance.edit(remoteId, recipe, replace: replace);
  // brings the new picture into the library before the editor closes
  await ref.read(backgroundSyncProvider).syncRemote();
}
