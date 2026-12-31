import 'dart:async';
import 'dart:convert';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/drime/smart_album.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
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

/// What fits a smart album now. It is looked up again when the library or the rules change.
final smartAlbumPhotosProvider = FutureProvider.autoDispose.family<List<BaseAsset>, String>((ref, id) async {
  final db = ref.watch(driftProvider);
  final album = ref.watch(smartAlbumsProvider.select((all) => all.where((album) => album.id == id).firstOrNull));
  final follow = followLibrary(ref);
  if (album == null) {
    return const [];
  }
  final ids = await DrimeService.instance.fitting(album.filters());
  final photos = <BaseAsset>[
    // SQLite takes no more than 32,766 of them at once
    for (var from = 0; from < ids.length; from += 10000)
      ...await db.remoteAssetRepository.getVisible(ids.skip(from).take(10000).toList()),
    ...(await db.localAssetRepository.getOnlyHere(ids.where(SmartIndex.isPhoneId))).values,
  ];
  follow(photos.whereType<RemoteAsset>().map((photo) => photo.id));
  return photos;
});
