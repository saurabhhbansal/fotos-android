import 'dart:async';
import 'dart:convert';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart_album.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

/// Kept on this phone for each account, also after signing out: `{account: [...]}`
abstract class _AccountList<T> extends Notifier<List<T>> {
  final StoreKey<String> _key;
  final T Function(Map<String, dynamic> json) _read;

  _AccountList(this._key, this._read);

  String? _account;

  Map<String, dynamic> _saved() {
    try {
      return jsonDecode(Store.tryGet(_key) ?? '{}') as Map<String, dynamic>;
    } on FormatException catch (error) {
      Logger('AccountList').severe('${_key.name} can not be read', error);
      return {};
    }
  }

  @override
  List<T> build() {
    _account = ref.watch(currentUserProvider.select((user) => user?.id));
    return [for (final entry in _saved()[_account] as List? ?? const []) _read(entry as Map<String, dynamic>)];
  }

  void _change(List<T> all) {
    final account = _account;
    if (account == null) {
      return;
    }
    state = all;
    unawaited(Store.put(_key, jsonEncode({..._saved(), account: all})));
  }
}

/// Folders for albums. They change nothing about the albums themselves.
final albumFoldersProvider = NotifierProvider<AlbumFolders, List<AlbumFolder>>(AlbumFolders.new);

class AlbumFolders extends _AccountList<AlbumFolder> {
  AlbumFolders() : super(StoreKey.albumFolders, AlbumFolder.fromJson);

  AlbumFolder create(String name) {
    final folder = AlbumFolder(id: const Uuid().v4(), name: name);
    _change([...state, folder]);
    return folder;
  }

  void rename(String id, String name) =>
      _change([for (final folder in state) folder.id == id ? folder.copyWith(name: name) : folder]);

  void delete(String id) => _change([
    for (final folder in state)
      if (folder.id != id) folder,
  ]);

  /// Without [to] the album goes back to the list of all albums.
  void move(String album, {String? to}) => _change([
    for (final folder in state)
      folder.copyWith(
        albums: [
          for (final other in folder.albums)
            if (other != album) other,
          if (folder.id == to) album,
        ],
      ),
  ]);
}

final smartAlbumsProvider = NotifierProvider<SmartAlbums, List<SmartAlbum>>(SmartAlbums.new);

class SmartAlbums extends _AccountList<SmartAlbum> {
  SmartAlbums() : super(StoreKey.smartAlbums, SmartAlbum.fromJson);

  /// One that is not kept yet
  SmartAlbum fresh() => SmartAlbum(id: const Uuid().v4());

  void keep(SmartAlbum album) => _change(
    state.any((other) => other.id == album.id)
        ? [for (final other in state) other.id == album.id ? album : other]
        : [...state, album],
  );

  void delete(String id) => _change([
    for (final album in state)
      if (album.id != id) album,
  ]);
}

/// Something that was looked for on this phone, with one of the photos that were found
class RecentSearch {
  final String text;
  final String? cover;

  const RecentSearch({required this.text, this.cover});

  factory RecentSearch.fromJson(Map<String, dynamic> json) =>
      RecentSearch(text: json['text'] as String, cover: json['cover'] as String?);

  Map<String, Object?> toJson() => {'text': text, 'cover': cover};
}

/// The newest first. They go when somebody signs out.
final recentSearchesProvider = NotifierProvider<RecentSearches, List<RecentSearch>>(RecentSearches.new);

class RecentSearches extends _AccountList<RecentSearch> {
  static const _most = 8;

  RecentSearches() : super(StoreKey.recentSearches, RecentSearch.fromJson);

  void remember(String text, {String? cover}) {
    final said = text.trim();
    if (said.isEmpty) {
      return;
    }
    bool isSame(RecentSearch search) => search.text.toLowerCase() == said.toLowerCase();
    final before = state.where(isSame).firstOrNull?.cover;
    _change(
      [
        RecentSearch(text: said, cover: cover ?? before),
        ...state.where((search) => !isSame(search)),
      ].take(_most).toList(),
    );
  }

  /// Another photo is on top now. Only of a search that is kept.
  void cover(String text, String cover) {
    if (state.any((search) => search.text == text && search.cover != cover)) {
      _change([for (final search in state) search.text == text ? RecentSearch(text: text, cover: cover) : search]);
    }
  }

  void clear() => _change(const []);
}

/// What fits a smart album now. It is looked up again when the library or the rules change.
final smartAlbumPhotosProvider = FutureProvider.autoDispose.family<List<BaseAsset>, String>((ref, id) async {
  final db = ref.watch(driftProvider);
  final album = ref.watch(smartAlbumsProvider.select((all) => all.where((album) => album.id == id).firstOrNull));
  final follow = followLibrary(ref);
  if (album == null) {
    return const [];
  }
  final ids = await DrimeService.instance.fitting(album.filters());
  final photos = (await photosByName(db, ids)).values.toList();
  follow(photos.map(photoName));
  return photos;
});
