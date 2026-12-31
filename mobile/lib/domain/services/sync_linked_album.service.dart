import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/store.provider.dart';
import 'package:immich_mobile/repositories/album_api_repository.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:logging/logging.dart';

final syncLinkedAlbumServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return SyncLinkedAlbumService(
    db.localAlbumRepository,
    db.remoteAlbumRepository,
    ref.watch(albumApiRepositoryProvider),
    ref.watch(storeServiceProvider),
  );
});

class SyncLinkedAlbumService {
  final LocalAlbumRepository _localAlbumRepository;
  final RemoteAlbumRepository _remoteAlbumRepository;
  final AlbumApiRepository _albumApiRepository;
  final StoreService _storeService;

  SyncLinkedAlbumService(
    this._localAlbumRepository,
    this._remoteAlbumRepository,
    this._albumApiRepository,
    this._storeService,
  );

  final _log = Logger("SyncLinkedAlbumService");

  /// Photos that waited for their backup join the albums they were put into.
  Future<void> fulfilWishes(String userId, {Completer<void>? cancellation}) async {
    for (final MapEntry(key: albumId, value: ids) in (await _remoteAlbumRepository.getFulfilledWishes(
      userId,
    )).entries) {
      try {
        final result = await _albumApiRepository.addAssets(
          albumId,
          ids.values.toSet(),
          abortTrigger: cancellation?.future,
        );
        await _remoteAlbumRepository.addAssets(albumId, result.added);
        final failed = result.failed.toSet();
        await _remoteAlbumRepository.removeWishes(
          albumId,
          assetIds: [
            for (final MapEntry(key: localId, value: id) in ids.entries)
              if (!failed.contains(id)) localId,
          ],
        );
      } catch (error, stack) {
        _log.warning("Photos could not join their album yet", error, stack);
      }
    }
  }

  Future<void> syncLinkedAlbums(String userId, {Completer<void>? cancellation}) async {
    final selectedAlbums = await _localAlbumRepository.getBackupAlbums();

    await Future.wait(
      selectedAlbums.map((localAlbum) async {
        var linkedRemoteAlbumId = localAlbum.linkedRemoteAlbumId;
        if (linkedRemoteAlbumId != null && SharedAlbums.isId(linkedRemoteAlbumId)) {
          // what is in the shared album already stays there: taking it out is up to the person
          await _localAlbumRepository.unlinkRemoteAlbum(localAlbum.id);
          linkedRemoteAlbumId = null;
        }
        linkedRemoteAlbumId ??= await _relinkByName(localAlbum, userId);
        if (linkedRemoteAlbumId == null) {
          _log.warning("No linked remote album ID found for local album: ${localAlbum.name}");
          return;
        }

        final remoteAlbum = await _remoteAlbumRepository.get(linkedRemoteAlbumId);
        if (remoteAlbum == null) {
          _log.warning("Linked remote album not found for ID: $linkedRemoteAlbumId");
          return;
        }

        await _remoteAlbumRepository.rememberLinked(localAlbum.id, linkedRemoteAlbumId);

        // get assets that are uploaded but not in the remote album. What was in it before was taken out by somebody.
        final assetIds = await _remoteAlbumRepository.getLinkedAssetIds(userId, localAlbum.id, linkedRemoteAlbumId);
        _log.fine("Syncing ${assetIds.length} assets to remote album: ${remoteAlbum.name}");
        if (assetIds.isNotEmpty) {
          final album = await _albumApiRepository.addAssets(
            remoteAlbum.id,
            assetIds,
            abortTrigger: cancellation?.future,
          );
          await _remoteAlbumRepository.addAssets(remoteAlbum.id, album.added);
          await _remoteAlbumRepository.rememberLinked(localAlbum.id, linkedRemoteAlbumId);
        }
      }),
    );
  }

  /// The albums of the library with this name. Never one that is shared: a whole folder of the phone would go to other
  /// people without anybody having chosen that.
  Future<List<RemoteAlbum>> _named(String name, String ownerId) async => [
    for (final album in await _remoteAlbumRepository.getAllByName(name, ownerId))
      if (!SharedAlbums.isId(album.id)) album,
  ];

  Future<String?> _relinkByName(LocalAlbum localAlbum, String ownerId) async {
    final remoteAlbums = await _named(localAlbum.name, ownerId);
    if (remoteAlbums.length != 1) {
      return null;
    }

    final remoteAlbum = remoteAlbums.single;
    await _linkToExistingRemoteAlbum(localAlbum, remoteAlbum);
    return remoteAlbum.id;
  }

  /// Gives each folder its album. One that was deleted is made again only when somebody just [asks] for the albums.
  Future<void> manageLinkedAlbums(List<LocalAlbum> localAlbums, String ownerId, {bool asks = false}) async {
    try {
      for (final album in localAlbums) {
        if (asks && album.linkedRemoteAlbumId == null) {
          await _remoteAlbumRepository.forgetLinked(album.id);
        }
        await _processLocalAlbum(album, ownerId);
      }
    } catch (error, stackTrace) {
      _log.severe("Error managing linked albums", error, stackTrace);
    }
  }

  /// Processes a single local album to ensure proper linking with remote albums
  Future<void> _processLocalAlbum(LocalAlbum localAlbum, String ownerId) {
    final linkedRemoteAlbumId = localAlbum.linkedRemoteAlbumId;

    if (linkedRemoteAlbumId != null && !SharedAlbums.isId(linkedRemoteAlbumId)) {
      return _handleLinkedAlbum(localAlbum);
    } else {
      // (linking it anew replaces a link to a shared album)
      return _handleUnlinkedAlbum(localAlbum, ownerId);
    }
  }

  /// Handles albums that are already linked to a remote album
  Future<void> _handleLinkedAlbum(LocalAlbum localAlbum) async {
    final remoteAlbumId = localAlbum.linkedRemoteAlbumId!;
    final remoteAlbum = await _remoteAlbumRepository.get(remoteAlbumId);

    final remoteAlbumExists = remoteAlbum != null;
    if (!remoteAlbumExists) {
      return _localAlbumRepository.unlinkRemoteAlbum(localAlbum.id);
    }
  }

  /// Handles albums that are not linked to any remote album
  Future<void> _handleUnlinkedAlbum(LocalAlbum localAlbum, String ownerId) async {
    final existingRemoteAlbum = (await _named(localAlbum.name, ownerId)).firstOrNull;

    if (existingRemoteAlbum != null) {
      return _linkToExistingRemoteAlbum(localAlbum, existingRemoteAlbum);
    } else if (!await _remoteAlbumRepository.wasLinked(localAlbum.id)) {
      return _createAndLinkNewRemoteAlbum(localAlbum);
    }
  }

  /// Links a local album to an existing remote album
  Future<void> _linkToExistingRemoteAlbum(LocalAlbum localAlbum, dynamic existingRemoteAlbum) {
    return _localAlbumRepository.linkRemoteAlbum(localAlbum.id, existingRemoteAlbum.id);
  }

  /// Creates a new remote album and links it to the local album
  Future<void> _createAndLinkNewRemoteAlbum(LocalAlbum localAlbum) async {
    dPrint(() => "Creating new remote album for local album: ${localAlbum.name}");
    final newRemoteAlbum = await _albumApiRepository.createDriftAlbum(
      localAlbum.name,
      _storeService.get(StoreKey.currentUser),
      assetIds: [],
    );
    await _remoteAlbumRepository.create(newRemoteAlbum, []);
    return _localAlbumRepository.linkRemoteAlbum(localAlbum.id, newRemoteAlbum.id);
  }
}
