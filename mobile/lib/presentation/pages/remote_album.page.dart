import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/album/add_to_album.dart';
import 'package:immich_mobile/presentation/widgets/album/album_folders.widget.dart';
import 'package:immich_mobile/presentation/widgets/album/pending_uploads_banner.widget.dart';
import 'package:immich_mobile/presentation/widgets/album/save_shared.dart';
import 'package:immich_mobile/presentation/widgets/bottom_sheet/remote_album_bottom_sheet.widget.dart';
import 'package:immich_mobile/presentation/widgets/map/album_map.dart';
import 'package:immich_mobile/presentation/widgets/remote_album/album_option.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/current_album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/remote_album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/library_arrangement.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:immich_mobile/providers/shared_albums.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:immich_mobile/widgets/common/remote_album_sliver_app_bar.dart';

@RoutePage()
class RemoteAlbumPage extends ConsumerStatefulWidget {
  final RemoteAlbum album;

  const RemoteAlbumPage({super.key, required this.album});

  @override
  ConsumerState<RemoteAlbumPage> createState() => _RemoteAlbumPageState();
}

class _RemoteAlbumPageState extends ConsumerState<RemoteAlbumPage> {
  late RemoteAlbum _album;
  @override
  void initState() {
    super.initState();
    _album = widget.album;
    final library = ref.read(libraryArrangementProvider.notifier);
    unawaited(Future.microtask(() => library.noteOpened(_album.id)));
    if (SharedAlbums.isId(_album.id)) {
      unawaited(refreshSharedAlbums(ref));
    }
  }

  Future<void> _saveAll() async {
    final photos = await ref.read(remoteAlbumServiceProvider).getAssets(_album.id);
    if (!mounted || photos.isEmpty) {
      return;
    }
    final isSure = await showDialog<bool>(
      context: context,
      builder: (context) => ConfirmDialog(
        title: context.t.save_all_to_library,
        content: context.t.save_to_library_all_confirm(count: photos.length),
        ok: context.t.save,
      ),
    );
    if (isSure == true && mounted) {
      await saveSharedPhotos(context, ref, photos);
    }
  }

  Future<void> _refresh() async {
    final problem = await refreshSharedAlbums(ref, force: true);
    if (problem != null && mounted) {
      ImmichToast.show(context: context, msg: problem, toastType: ToastType.error);
    }
  }

  Future<void> addAssets(BuildContext context) async {
    final notifier = ref.read(remoteAlbumProvider.notifier);
    final albumAssets = await notifier.getAssets(_album.id);
    if (!context.mounted) {
      return;
    }

    final newAssets = await context.pushRoute<Set<BaseAsset>>(
      AssetSelectionTimelineRoute(lockedSelectionAssets: albumAssets.toSet()),
    );

    if (newAssets == null || newAssets.isEmpty || !context.mounted) {
      return;
    }

    await addToAlbum(context, ref, _album, newAssets);
  }

  Future<void> toggleAlbumOrder() async {
    await ref.read(remoteAlbumProvider.notifier).toggleAlbumOrder(_album.id);

    ref.invalidate(timelineServiceProvider);
  }

  Future<void> togglePinned() async {
    try {
      final updated = await ref.read(remoteAlbumProvider.notifier).updateAlbum(_album.id, isPinned: !_album.isPinned);
      if (!mounted || updated == null) {
        return;
      }

      setState(() {
        _album = updated;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }

      ImmichToast.show(context: context, msg: context.t.errors.unable_to_update_album_info, toastType: ToastType.error);
    }
  }

  Future<void> toggleExcludedFromTimeline() async {
    final isExcluded = !_album.isExcludedFromTimeline;
    try {
      await ref.read(remoteAlbumProvider.notifier).setExcludedFromTimeline(_album.id, isExcluded);
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to keep the album out of All Photos");
      return;
    }
    if (!mounted) {
      return;
    }

    setState(() {
      _album = _album.copyWith(isExcludedFromTimeline: isExcluded);
    });
    ImmichToast.show(
      context: context,
      msg: isExcluded ? context.t.album_excluded_from_all_photos : context.t.album_included_in_all_photos,
    );
  }

  Future<void> deleteAlbum(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(context.t.delete_album),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(context.t.album_delete_confirmation(album: _album.name)),
              const SizedBox(height: 8),
              Text(
                SharedAlbums.isId(_album.id)
                    ? context.t.share_album_delete_description
                    : context.t.album_delete_confirmation_description,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.t.cancel)),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: Text(context.t.delete_album),
            ),
          ],
        );
      },
    );

    if (confirmed == true) {
      try {
        if (!context.mounted) {
          return;
        }

        await ref.read(remoteAlbumProvider.notifier).deleteAlbum(_album.id);
        if (!context.mounted) {
          return;
        }

        ImmichToast.show(context: context, msg: context.t.album_deleted, toastType: ToastType.success);

        // back to where it was opened from
        unawaited(context.maybePop());
      } catch (e) {
        if (!context.mounted) {
          return;
        }

        ImmichToast.show(
          context: context,
          msg: serverErrorMessage(e) ?? context.t.album_viewer_appbar_share_err_delete,
          toastType: ToastType.error,
        );
      }
    }
  }

  Future<void> showEditTitleAndDescription(BuildContext context) async {
    final result = await showDialog<_EditAlbumData?>(
      context: context,
      barrierDismissible: true,
      builder: (context) => _EditAlbumDialog(album: _album),
    );

    if (!context.mounted) {
      return;
    }

    if (result != null) {
      setState(() {
        _album = _album.copyWith(name: result.name, description: result.description ?? '');
      });
      unawaited(HapticFeedback.mediumImpact());
    }
  }

  Future<void> showActivity(BuildContext context) async {
    unawaited(context.pushRoute(ActivitiesRoute(album: _album)));
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final isOwner = user != null && user.id == _album.ownerId;
    final isShared = SharedAlbums.isId(_album.id);
    final canEdit = ref.watch(canEditAlbumProvider(_album.id)).valueOrNull ?? false;

    return ProviderScope(
      overrides: [
        timelineServiceProvider.overrideWith((ref) {
          final timelineService = ref.watch(timelineFactoryProvider).remoteAlbum(albumId: _album.id);
          ref.onDispose(timelineService.dispose);
          return timelineService;
        }),
        currentRemoteAlbumScopedProvider.overrideWithValue(_album),
      ],
      child: _RefreshShared(
        onRefresh: isShared ? _refresh : null,
        child: Timeline(
          topSliverWidget: PendingUploadsBanner(albumId: _album.id),
          appBar: RemoteAlbumSliverAppBar(
            kebabMenu: _AlbumKebabMenu(
              album: _album,
              onDeleteAlbum: () => deleteAlbum(context),
              onAddPhotos: canEdit ? () => addAssets(context) : null,
              onSaveAll: isShared ? () => unawaited(_saveAll()) : null,
              onToggleAlbumOrder: () => toggleAlbumOrder(),
              onEditAlbum: isOwner ? () => showEditTitleAndDescription(context) : null,
              onTogglePinned: isOwner ? () => togglePinned() : null,
              // what is shared is never in All Photos
              onToggleExcludedFromTimeline: isShared ? null : () => toggleExcludedFromTimeline(),
              onShowOptions: _album.ownerId == SharedAlbums.icloudId
                  ? null
                  : () => context.pushRoute(AlbumOptionsRoute(album: _album)),
              onMoveToFolder: () => unawaited(moveAlbumToFolder(context, ref, _album)),
              onShowMap: () => unawaited(showAlbumOnMap(context, ref, _album)),
            ),
            onEditTitle: isOwner ? () => showEditTitleAndDescription(context) : null,
            onActivity: () => showActivity(context),
          ),
          bottomSheet: RemoteAlbumBottomSheet(album: _album),
        ),
      ),
    );
  }
}

class _EditAlbumData {
  final String name;
  final String? description;

  const _EditAlbumData({required this.name, this.description});
}

class _EditAlbumDialog extends ConsumerStatefulWidget {
  final RemoteAlbum album;

  const _EditAlbumDialog({required this.album});

  @override
  ConsumerState<_EditAlbumDialog> createState() => _EditAlbumDialogState();
}

class _EditAlbumDialogState extends ConsumerState<_EditAlbumDialog> {
  late final TextEditingController titleController;
  late final TextEditingController descriptionController;
  final formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    titleController = TextEditingController(text: widget.album.name);
    descriptionController = TextEditingController(
      text: widget.album.description.isEmpty ? '' : widget.album.description,
    );
  }

  @override
  void dispose() {
    titleController.dispose();
    descriptionController.dispose();
    super.dispose();
  }

  Future<void> _handleSave() async {
    if (formKey.currentState?.validate() != true) {
      return;
    }

    try {
      final newTitle = titleController.text.trim();
      final newDescription = descriptionController.text.trim();

      await ref
          .read(remoteAlbumProvider.notifier)
          .updateAlbum(widget.album.id, name: newTitle, description: newDescription);
      if (!mounted) {
        return;
      }

      Navigator.of(
        context,
      ).pop(_EditAlbumData(name: newTitle, description: newDescription.isEmpty ? null : newDescription));
    } catch (e) {
      if (!mounted) {
        return;
      }

      ImmichToast.show(
        context: context,
        msg: serverErrorMessage(e) ?? context.t.errors.unable_to_update_album_info,
        toastType: ToastType.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
      child: SingleChildScrollView(
        child: Container(
          padding: const EdgeInsets.all(16),
          constraints: const BoxConstraints(maxWidth: 550),
          child: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.edit_outlined, color: context.colorScheme.primary, size: 24),
                    const SizedBox(width: 12),
                    Text(context.t.edit_album, style: context.textTheme.titleMedium),
                  ],
                ),
                const SizedBox(height: 24),

                // Album Name
                Text(
                  context.t.album_name.toUpperCase(),
                  style: context.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                TextFormField(
                  controller: titleController,
                  maxLines: 1,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
                    filled: true,
                    fillColor: context.colorScheme.surface,
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return context.t.name_required;
                    }

                    return null;
                  },
                ),
                const SizedBox(height: 18),

                if (!SharedAlbums.isId(widget.album.id)) ...[
                  // Description
                  Text(
                    context.t.description.toUpperCase(),
                    style: context.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  TextFormField(
                    controller: descriptionController,
                    maxLines: 4,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
                      filled: true,
                      fillColor: context.colorScheme.surface,
                    ),
                  ),
                  const SizedBox(height: 24),
                ],

                // Action Buttons
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.of(context).pop(null), child: Text(context.t.cancel)),
                    const SizedBox(width: 12),
                    FilledButton(onPressed: _handleSave, child: Text(context.t.save)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AlbumKebabMenu extends ConsumerWidget {
  final RemoteAlbum album;
  final VoidCallback? onDeleteAlbum;
  final VoidCallback? onAddPhotos;
  final VoidCallback? onSaveAll;
  final VoidCallback? onToggleAlbumOrder;
  final VoidCallback? onEditAlbum;
  final VoidCallback? onTogglePinned;
  final VoidCallback? onToggleExcludedFromTimeline;
  final VoidCallback? onShowOptions;
  final VoidCallback? onMoveToFolder;
  final VoidCallback? onShowMap;

  const _AlbumKebabMenu({
    required this.album,
    this.onDeleteAlbum,
    this.onAddPhotos,
    this.onSaveAll,
    this.onToggleAlbumOrder,
    this.onEditAlbum,
    this.onTogglePinned,
    this.onToggleExcludedFromTimeline,
    this.onShowOptions,
    this.onMoveToFolder,
    this.onShowMap,
  });

  double _calculateScrollProgress(FlexibleSpaceBarSettings? settings) {
    if (settings?.maxExtent == null || settings?.minExtent == null) {
      return 1.0;
    }

    final deltaExtent = settings!.maxExtent - settings.minExtent;
    if (deltaExtent <= 0.0) {
      return 1.0;
    }

    return (1.0 - (settings.currentExtent - settings.minExtent) / deltaExtent).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = context.dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
    final scrollProgress = _calculateScrollProgress(settings);

    final iconColor = Color.lerp(Colors.white, context.primaryColor, scrollProgress);
    final iconShadows = [
      if (scrollProgress < 0.95)
        Shadow(offset: const Offset(0, 2), blurRadius: 5, color: Colors.black.withValues(alpha: 0.5))
      else
        const Shadow(offset: Offset(0, 2), blurRadius: 0, color: Colors.transparent),
    ];

    final user = ref.watch(currentUserProvider);
    final isOwner = user != null && user.id == album.ownerId;

    final canPin = ref.watch(serverInfoProvider.select((state) => state.serverVersion.supportsAlbumPinning));

    return RemoteAlbumOption(
      iconColor: iconColor,
      iconShadows: iconShadows,
      onDeleteAlbum: isOwner ? onDeleteAlbum : null,
      onAddPhotos: onAddPhotos,
      onSaveAll: onSaveAll,
      // (the order of a shared album is only for this phone)
      onToggleAlbumOrder: isOwner || SharedAlbums.isId(album.id) ? onToggleAlbumOrder : null,
      onEditAlbum: onEditAlbum,
      onTogglePinned: isOwner && canPin ? onTogglePinned : null,
      isPinned: album.isPinned,
      onToggleExcludedFromTimeline: onToggleExcludedFromTimeline,
      isExcludedFromTimeline: album.isExcludedFromTimeline,
      onShowOptions: onShowOptions,
      onMoveToFolder: onMoveToFolder,
      onShowMap: onShowMap,
    );
  }
}

/// Pulling down looks for what others added to a shared album.
class _RefreshShared extends StatelessWidget {
  final Future<void> Function()? onRefresh;
  final Widget child;

  const _RefreshShared({required this.onRefresh, required this.child});

  @override
  Widget build(BuildContext context) =>
      onRefresh == null ? child : RefreshIndicator(onRefresh: onRefresh!, edgeOffset: 95, child: child);
}
