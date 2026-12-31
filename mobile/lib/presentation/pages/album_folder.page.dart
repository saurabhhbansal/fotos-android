import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/album/album_selector.widget.dart';
import 'package:immich_mobile/providers/album_lists.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/common/text_dialog.dart';

/// The albums in a folder
@RoutePage()
class AlbumFolderPage extends ConsumerWidget {
  final String folderId;

  const AlbumFolderPage({super.key, required this.folderId});

  Future<void> _rename(BuildContext context, WidgetRef ref, String name) async {
    final changed = await askForText(context, title: context.t.album_folder_name, text: name);
    if (changed != null) {
      ref.read(albumFoldersProvider.notifier).rename(folderId, changed);
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final isSure = await showDialog<bool>(
      context: context,
      builder: (context) => ConfirmDialog(
        title: context.t.album_folder_delete,
        content: context.t.album_folder_delete_about,
        ok: context.t.delete,
      ),
    );
    if (isSure == true && context.mounted) {
      await context.maybePop();
      ref.read(albumFoldersProvider.notifier).delete(folderId);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = ref.watch(albumFoldersProvider).where((folder) => folder.id == folderId).firstOrNull?.name ?? '';
    return Scaffold(
      appBar: AppBar(
        title: Text(name),
        actions: [
          IconButton(
            tooltip: context.t.new_album,
            onPressed: () => context.pushRoute(CreateAlbumRoute(folderId: folderId)),
            icon: const Icon(Icons.add_rounded),
          ),
          PopupMenuButton<VoidCallback>(
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(value: () => unawaited(_rename(context, ref, name)), child: Text(context.t.rename)),
              PopupMenuItem(value: () => unawaited(_delete(context, ref)), child: Text(context.t.delete)),
            ],
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          AlbumSelector.inFolder(
            folderId,
            onAlbumSelected: (album) => unawaited(context.pushRoute(RemoteAlbumRoute(album: album))),
          ),
        ],
      ),
    );
  }
}
