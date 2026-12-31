import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';

final _stateProvider = Provider.family.autoDispose<List<String>?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source));
  final assetIds = assets.remote().map((asset) => asset.id).toList(growable: false);
  return assetIds.isEmpty ? null : assetIds;
}, dependencies: [assetsActionProvider]);

/// The photos this account may take out of a shared album: all of an own one, in others those it added
final sharedRemovableProvider = FutureProvider.autoDispose.family<Set<String>, String>((ref, albumId) async {
  final answer = await DrimeService.instance.call('share', {'album': albumId, 'action': 'removable'});
  return (answer['ids'] as List).cast<String>().toSet();
});

class RemoveFromAlbumAction extends AssetActionBuilder {
  final String albumId;

  const RemoveFromAlbumAction({required super.source, required this.albumId});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final assetIds = ref.watch(_stateProvider(source));
    if (assetIds == null) {
      return null;
    }
    final isShared = SharedAlbums.isId(albumId);
    if (isShared && !(ref.watch(sharedRemovableProvider(albumId)).valueOrNull?.containsAll(assetIds) ?? false)) {
      return null;
    }

    return .new(
      icon: Icons.remove_circle_outline,
      label: context.t.remove_from_album,
      onAction: () => _remove(context, ref, assetIds, isShared: isShared),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, List<String> assetIds, {required bool isShared}) async {
    final albumService = ref.read(remoteAlbumServiceProvider);
    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));

    if (isShared) {
      final isSure = await showDialog<bool>(
        context: context,
        builder: (context) => ConfirmDialog(
          title: context.t.remove_from_album,
          content: context.t.share_album_remove_photos_confirm,
          ok: context.t.remove,
        ),
      );
      if (isSure != true || !context.mounted) {
        return;
      }
    }

    try {
      final count = await albumService.removeAssets(albumId: albumId, assetIds: assetIds);
      if (!context.mounted) {
        return;
      }

      toastService.success(context.t.remove_from_album_action_prompt(count: count));
      clearSelection();
    } on DrimeException catch (error) {
      toastService.error(error.message);
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to remove the assets from the album");
    }
  }
}
