import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/library_arrangement.provider.dart';

typedef AlbumShortcut = ({String id, String name});

/// The albums that are opened most, for the menu of the app's icon. (The locked folder is no album.)
final appShortcutsProvider = Provider.autoDispose<List<AlbumShortcut>>((ref) {
  final opened = ref.watch(libraryArrangementProvider.select((library) => library.opened));
  final albums = ref.watch(remoteAlbumProvider.select((state) => state.albums));
  return mostOpened([for (final album in albums) (id: album.id, name: album.name)], opened);
});

/// The first three of [albums] by how often each was [opened]
List<AlbumShortcut> mostOpened(List<AlbumShortcut> albums, Map<String, int> opened) => albums
    .where((album) => (opened[album.id] ?? 0) > 0 && album.name.isNotEmpty)
    .sorted((a, b) => opened[b.id]!.compareTo(opened[a.id]!))
    .take(3)
    .toList();
