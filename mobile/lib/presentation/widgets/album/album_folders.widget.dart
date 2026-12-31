import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/album_lists.provider.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/text_dialog.dart';

/// Asks for a name and makes a folder for albums.
Future<String?> newAlbumFolder(BuildContext context, WidgetRef ref) async {
  final folders = ref.read(albumFoldersProvider.notifier);
  final name = await askForText(context, title: context.t.new_album_folder, hint: context.t.album_folder_name);
  return name == null ? null : folders.create(name).id;
}

/// Asks where [album] should be: in a folder, a new one, or in none.
Future<void> moveAlbumToFolder(BuildContext context, WidgetRef ref, RemoteAlbum album) async {
  final folders = ref.read(albumFoldersProvider);
  final change = ref.read(albumFoldersProvider.notifier);
  final now = folders.where((folder) => folder.albums.contains(album.id)).firstOrNull?.id;
  Widget option(BuildContext context, String title, IconData icon, String id, {bool isNow = false}) =>
      SimpleDialogOption(
        onPressed: () => context.pop(id),
        child: Row(
          children: [
            Icon(icon),
            const SizedBox(width: 16),
            Expanded(child: Text(title)),
            if (isNow) const Icon(Icons.check_rounded),
          ],
        ),
      );
  final chosen = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(context.t.move_to_folder),
      children: [
        option(context, context.t.no_folder, Icons.folder_off_outlined, '', isNow: now == null),
        for (final folder in folders)
          option(context, folder.name, Icons.folder_outlined, folder.id, isNow: folder.id == now),
        option(context, context.t.new_album_folder, Icons.create_new_folder_outlined, '+'),
      ],
    ),
  );
  if (chosen == null || !context.mounted) {
    return;
  }
  final to = chosen == '+' ? await newAlbumFolder(context, ref) : chosen;
  if (to != null) {
    change.move(album.id, to: to.isEmpty ? null : to);
  }
}

/// Folders and smart albums, above the albums
class AlbumExtras extends ConsumerWidget {
  const AlbumExtras({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final folders = ref.watch(albumFoldersProvider);
    final smart = ref.watch(smartAlbumsProvider);
    // an album that was deleted may still be named in a folder
    final there = ref.watch(remoteAlbumProvider.select((state) => {for (final album in state.albums) album.id}));
    return SliverList.list(
      children: [
        for (final folder in folders)
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(folder.name),
            subtitle: Text(context.t.album_count(count: folder.albums.where(there.contains).length)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => context.pushRoute(AlbumFolderRoute(folderId: folder.id)),
          ),
        for (final album in smart)
          ListTile(
            leading: const Icon(Icons.auto_awesome_mosaic_outlined),
            title: Text(album.name),
            subtitle: Text(context.t.smart_album),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => context.pushRoute(SmartAlbumRoute(albumId: album.id)),
          ),
      ],
    );
  }
}
