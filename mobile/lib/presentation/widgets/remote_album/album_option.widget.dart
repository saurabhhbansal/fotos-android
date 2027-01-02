import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/action_buttons/base_action_button.widget.dart';

class RemoteAlbumOption extends StatelessWidget {
  const RemoteAlbumOption({
    super.key,
    this.onAddPhotos,
    this.onSaveAll,
    this.onAddUsers,
    this.onDeleteAlbum,
    this.onLeaveAlbum,
    this.onCreateSharedLink,
    this.onToggleAlbumOrder,
    this.onEditAlbum,
    this.onTogglePinned,
    this.onToggleExcludedFromTimeline,
    this.onShowOptions,
    this.onMoveToFolder,
    this.onShowMap,
    this.isPinned = false,
    this.isExcludedFromTimeline = false,
    this.iconColor,
    this.iconShadows,
  });

  final VoidCallback? onAddPhotos;
  final VoidCallback? onSaveAll;
  final VoidCallback? onAddUsers;
  final VoidCallback? onDeleteAlbum;
  final VoidCallback? onLeaveAlbum;
  final VoidCallback? onCreateSharedLink;
  final VoidCallback? onToggleAlbumOrder;
  final VoidCallback? onEditAlbum;
  final VoidCallback? onTogglePinned;
  final VoidCallback? onToggleExcludedFromTimeline;
  final VoidCallback? onShowOptions;
  final VoidCallback? onMoveToFolder;
  final VoidCallback? onShowMap;
  final bool isPinned;
  final bool isExcludedFromTimeline;
  final Color? iconColor;
  final List<Shadow>? iconShadows;

  @override
  Widget build(BuildContext context) {
    final theme = context.themeData;
    final menuChildren = <Widget>[];

    if (onEditAlbum != null) {
      menuChildren.add(
        BaseActionButton(label: context.t.edit_album, iconData: Icons.edit, onPressed: onEditAlbum, menuItem: true),
      );
    }

    if (onAddPhotos != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.add_photos,
          iconData: Icons.add_a_photo,
          onPressed: onAddPhotos,
          menuItem: true,
        ),
      );
    }

    if (onSaveAll != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.save_all_to_library,
          iconData: Icons.download,
          onPressed: onSaveAll,
          menuItem: true,
        ),
      );
    }

    if (onAddUsers != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.album_viewer_page_share_add_users,
          iconData: Icons.group_add,
          onPressed: onAddUsers,
          menuItem: true,
        ),
      );
    }

    if (onLeaveAlbum != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.leave_album,
          iconData: Icons.person_remove_rounded,
          onPressed: onLeaveAlbum,
          menuItem: true,
        ),
      );
    }

    if (onToggleAlbumOrder != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.change_display_order,
          iconData: Icons.swap_vert_rounded,
          onPressed: onToggleAlbumOrder,
          menuItem: true,
        ),
      );
    }

    if (onCreateSharedLink != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.create_shared_link,
          iconData: Icons.link,
          onPressed: onCreateSharedLink,
          menuItem: true,
        ),
      );
    }

    if (onShowMap != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.show_album_on_map,
          iconData: Icons.map_outlined,
          onPressed: onShowMap,
          menuItem: true,
        ),
      );
    }

    if (onMoveToFolder != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.move_to_folder,
          iconData: Icons.drive_file_move_outline,
          onPressed: onMoveToFolder,
          menuItem: true,
        ),
      );
    }

    if (onTogglePinned != null) {
      menuChildren.add(
        BaseActionButton(
          label: isPinned ? context.t.unpin_album : context.t.pin_album,
          iconData: isPinned ? Icons.push_pin : Icons.push_pin_outlined,
          onPressed: onTogglePinned,
          menuItem: true,
        ),
      );
    }

    if (onToggleExcludedFromTimeline != null) {
      menuChildren.add(
        MergeSemantics(
          child: Semantics(
            checked: isExcludedFromTimeline,
            child: BaseActionButton(
              label: context.t.exclude_from_all_photos,
              iconData: isExcludedFromTimeline ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
              onPressed: onToggleExcludedFromTimeline,
              menuItem: true,
            ),
          ),
        ),
      );
    }

    if (onShowOptions != null) {
      menuChildren.add(
        BaseActionButton(
          label: context.t.share_album,
          iconData: Icons.group_add_rounded,
          onPressed: onShowOptions,
          menuItem: true,
        ),
      );
    }

    if (onDeleteAlbum != null) {
      menuChildren.add(const Divider(height: 1));
      menuChildren.add(
        BaseActionButton(
          label: context.t.delete_album,
          iconData: Icons.delete,
          iconColor: context.isDarkTheme ? Colors.red[400] : Colors.red[800],
          onPressed: onDeleteAlbum,
          menuItem: true,
        ),
      );
    }

    return MenuAnchor(
      consumeOutsideTap: true,
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(theme.scaffoldBackgroundColor),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.grey),
        elevation: const WidgetStatePropertyAll(4),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 6)),
      ),
      menuChildren: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 150),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: menuChildren,
          ),
        ),
      ],
      builder: (context, controller, child) {
        return IconButton(
          tooltip: context.t.more,
          icon: Icon(Icons.more_vert_rounded, color: iconColor ?? Colors.white, shadows: iconShadows),
          onPressed: () => controller.isOpen ? controller.close() : controller.open(),
        );
      },
    );
  }
}
