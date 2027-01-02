part of 'drime_server.dart';

/// Shared albums as Immich's app wants them: albums of an owner with other people in them. Their photos belong to nobody
/// who is known to the app, so that they are in no timeline, no count and no backup.
extension _Shared on DrimeServer {
  static const _album = 5;
  static const _stranger = 6;
  static final _nobody = DrimeServer._id(_stranger, 0);

  static String sharedId(SharedAlbum album) => DrimeServer._id(_album, album.folder);

  static int? _folderOf(String id) => RegExp('^00000000-0000-4000-800$_album-[0-9a-f]{12}\$').hasMatch(id)
      ? int.parse(id.substring(24), radix: 16)
      : null;

  static String _personId(int? id, String email) {
    if (id != null) {
      return DrimeServer.userId(id);
    }
    final bytes = sha256.convert(utf8.encode(email.toLowerCase())).bytes;
    return DrimeServer._id(_stranger, bytes.take(6).fold<int>(0, (number, byte) => number * 256 + byte));
  }

  static Map<String, Object?> _user(String id, String email, String? name) => {
    'id': id,
    'email': email,
    'name': name ?? email,
    'avatarColor': 'primary',
    'deletedAt': null,
    'profileChangedAt': DrimeServer._epoch,
    'hasProfileImage': false,
  };

  Iterable<Map<String, Object?>> _strangers() sync* {
    if (shared.albums.isNotEmpty) {
      yield _user(_nobody, '', 'Fotos');
    }
    for (final album in shared.albums) {
      if (!album.isMine) {
        yield _user(_ownerOf(album), album.owner?.email ?? '', album.owner?.name ?? 'Drime');
      }
      for (final person in album.people) {
        yield _user(_personId(person.id, person.email), person.email, person.name);
      }
    }
  }

  String _ownerOf(SharedAlbum album) => album.isSynced
      ? SharedAlbums.icloudId
      : album.isMine
      ? DrimeServer.userId(_account!.id)
      : _personId(album.owner?.id, album.owner?.email ?? 'folder ${album.folder}');

  Map<String, Object?> _sharedAlbum(SharedAlbum album) => {
    'id': sharedId(album),
    'name': album.name,
    'description': '',
    'createdAt': album.changed.toIso8601String(),
    'updatedAt': album.changed.toIso8601String(),
    'isActivityEnabled': false,
    'isPinned': album.isPinned,
    'order': album.order ?? 'asc',
    'thumbnailAssetId': album.photos.isEmpty ? null : DrimeServer.assetId(album.photos.last.entry.id),
  };

  /// The people in it with what they may do, this account included when the album is somebody else's
  List<(String, String)> _roles(SharedAlbum album) => [
    (_ownerOf(album), 'owner'),
    if (!album.isMine) (DrimeServer.userId(_account!.id), album.canAdd == false ? 'viewer' : 'editor'),
    for (final person in album.people)
      if (_personId(person.id, person.email) case final id when id != _ownerOf(album))
        (id, person.canEdit ?? false ? 'editor' : 'viewer'),
  ];

  Map<String, Object?> _sharedAsset(SharedPhoto photo) {
    final entry = photo.entry;
    final taken = photo.taken.toIso8601String();
    return {
      'id': DrimeServer.assetId(entry.id),
      'ownerId': _nobody,
      'checksum': '${SharedAlbums.copyMark}${entry.id}',
      'originalFileName': SharedText.fileName(entry.name),
      'type': DrimeMedia.isVideo(entry) ? 'VIDEO' : 'IMAGE',
      'createdAt': taken,
      'fileCreatedAt': taken,
      'fileModifiedAt': taken,
      'localDateTime': photo.clock.toIso8601String(),
      'deletedAt': null,
      'duration': photo.duration?.inMilliseconds,
      'height': null,
      'width': null,
      'isEdited': false,
      'isFavorite': false,
      'libraryId': null,
      'livePhotoVideoId': photo.motion == null ? null : DrimeServer.assetId(photo.motion!.id),
      'stackId': null,
      'thumbhash': null,
      'visibility': _timeline,
    };
  }

  Map<String, Object?> _sharedExif(SharedPhoto photo) => {
    for (final key in _Photos._exifFields) key: null,
    'assetId': DrimeServer.assetId(photo.entry.id),
    'dateTimeOriginal': photo.taken.toIso8601String(),
    'modifyDate': null,
    'fileSizeInByte': photo.entry.size,
  };

  Map<String, Object?> _fullShared(SharedAlbum album) {
    final synced = _sharedAlbum(album);
    final people = {for (final person in _strangers()) person['id']: person};
    return {
      for (final key in ['id', 'description', 'createdAt', 'updatedAt', 'isActivityEnabled', 'isPinned', 'order'])
        key: synced[key],
      'albumName': synced['name'],
      'albumThumbnailAssetId': synced['thumbnailAssetId'],
      'albumUsers': [
        for (final (id, role) in _roles(album))
          {
            'role': role,
            'user':
                id == DrimeServer.userId(_account!.id)
                      ? _Photos._person(_account!)
                      : {...?people[id], 'profileImagePath': ''}
                  ..remove('deletedAt')
                  ..remove('hasProfileImage'),
          },
      ],
      'assetCount': album.photos.length,
      'hasSharedLink': album.link != null,
      'shared': true,
    };
  }

  /// Immich's calls about albums, for one that is shared. false: it is about something else
  Future<bool> _sharedCall(HttpRequest request, String method, List<String> path) async {
    if (path.length < 2 || path.first != 'albums') {
      return false;
    }
    final folder = _folderOf(path[1]);
    if (folder == null) {
      return false;
    }
    final album = shared.require(folder);
    switch ((method, path.skip(2).toList())) {
      case ('GET', []):
        await DrimeServer._reply(request, _fullShared(album));
      case ('PATCH' || 'PUT', []):
        final body = await DrimeServer._body(request);
        if (body['albumName'] case final String name when name.trim().isNotEmpty) {
          await shared.rename(folder, name);
        }
        await shared.arrange(folder, isPinned: body['isPinned'] as bool?, order: body['order'] as String?);
        await DrimeServer._reply(request, _fullShared(shared.require(folder)));
      case ('DELETE', []):
        await (album.isMine ? shared.delete(folder) : shared.leave(folder));
        await DrimeServer._noContent(request);
      case ('PUT', ['assets']):
        final ids = ((await DrimeServer._body(request))['ids'] as List? ?? const []).cast<String>();
        await DrimeServer._reply(request, await _addShared(folder, ids));
      case ('DELETE', ['assets']):
        final ids = ((await DrimeServer._body(request))['ids'] as List? ?? const []).cast<String>();
        final gone = await shared.remove(folder, ids.map(DrimeServer._entryId).nonNulls);
        await DrimeServer._reply(request, [
          for (final id in ids)
            if (gone.contains(DrimeServer._entryId(id)))
              {'id': id, 'success': true}
            else
              {'id': id, 'success': false, 'error': 'no_permission'},
        ]);
      case ('DELETE', ['user', final id]):
        if (id == DrimeServer.userId(_account!.id) || id == 'me') {
          await shared.leave(folder);
        } else {
          await shared.removePerson(folder, _userOf(id));
        }
        await DrimeServer._noContent(request);
      default:
        return false;
    }
    return true;
  }

  static int _userOf(String id) => RegExp(r'^00000000-0000-4000-8001-[0-9a-f]{12}$').hasMatch(id)
      ? int.parse(id.substring(24), radix: 16)
      : throw const DrimeException(
          409,
          'Drime didn’t say who this person is, so access can’t be changed here. Change it on drime.cloud.',
        );

  Future<Map<String, SharedSource>> _sources(List<String> ids) async => {
    for (final id in ids)
      if (_items([id]).firstOrNull case final item? when _isOpen(item)) id: await _source(item),
  };

  /// A line per step: `done` and `total`; at the end how many are in the album, and why the others are not
  Future<void> _addWithProgress(HttpRequest request, int folder, List<String> ids) async {
    shared.require(folder);
    final response = _lines(request);
    void line(Map<String, Object?> data) => response.write('${jsonEncode(data)}\n');
    final waiting = Timer.periodic(heartbeat, (_) => line(const {}));
    try {
      final sources = await _sources(ids);
      final result = await shared.add(
        folder,
        sources.values.toList(),
        progress: (done) => line({'done': done, 'total': ids.length}),
      );
      line({'added': result.done, 'failed': ids.length - result.done, 'reason': result.reason});
    } catch (error) {
      line(_problem(error));
    } finally {
      waiting.cancel();
    }
    await response.close();
  }

  static HttpResponse _lines(HttpRequest request) => request.response
    ..statusCode = HttpStatus.ok
    ..bufferOutput = false
    ..headers.set(HttpHeaders.contentTypeHeader, 'application/jsonlines+json; charset=utf-8');

  static Map<String, Object?> _problem(Object error) => switch (error) {
    final DrimeException error => {'error': SharedAlbums.explain(error), 'status': error.status},
    IOException() => const {'error': 'The connection to Drime was lost.', 'status': 0},
    _ => {'error': '${error.runtimeType}', 'status': 0},
  };

  Future<List<Map<String, Object?>>> _addShared(int folder, List<String> ids) async {
    final album = shared.require(folder);
    final sources = await _sources(ids);
    final before = {for (final photo in album.photos) photo.entry.id};
    final result = await shared.add(folder, sources.values.toList());
    if (result.done == 0 && result.reason != null) {
      throw DrimeException(409, result.reason!);
    }
    // which of them failed is not known one by one: only how many
    final added = shared.require(folder).photos.where((photo) => !before.contains(photo.entry.id)).length;
    var left = max(result.done, added);
    return [
      for (final id in ids)
        if (sources.containsKey(id) && left-- > 0)
          {'id': id, 'success': true}
        else
          {'id': id, 'success': false, 'error': 'not_found'},
    ];
  }

  Future<SharedSource> _source(DrimeItem item) async {
    final edit = _editOf(item.entry);
    final read = details.of(item.entry);
    final size = _sizeOf(item.entry);
    final edited = edit == null ? null : await _finished(item.entry, edit);
    if (edit != null && edited == null) {
      // the original can show what was cut away
      throw const DrimeException(409, 'This photo was edited with a newer version of Fotos. Share it from there.');
    }
    final taken = _taken(item);
    return (
      main: item.entry,
      motion: item.motionId == null || edit != null ? null : library.entry(item.motionId!),
      // an edited photo is shared as it looks now
      edited: edited,
      taken: taken,
      offset: _clock(item).difference(DateTime.fromMillisecondsSinceEpoch(taken.millisecondsSinceEpoch, isUtc: true)),
      ratio: size == null || size.height == 0 ? null : size.width / size.height,
      duration: read?.duration,
    );
  }

  static Map<String, Object?>? _who(int? id, String? name, String? email) =>
      id == null && name == null && email == null ? null : {'id': id, 'name': name ?? email, 'email': email};

  /// Whom and what the person hid in shared albums, the albums they are invited to, and who is behind something they want
  /// to report. `hide` and `show`: a list of kind, id and name
  Future<void> _sharedHidden(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final action = body['action'];
    if (action == 'about') {
      return DrimeServer._reply(request, _about('${body['album']}', body['asset'] as String?, body['comment'] as int?));
    }
    if (action == 'hide' || action == 'show') {
      await shared.hide([
        for (final entry in (body['entries'] as List).cast<Map>())
          (kind: HiddenKind.values.byName('${entry['kind']}'), id: entry['id'] as int, name: entry['name'] as String?),
      ], isHidden: action == 'hide');
    }
    return DrimeServer._reply(request, {
      'invitations': [
        for (final album in shared.invitations)
          {
            'folder': album.folder,
            'album': album.name,
            'person': _who(album.owner?.id, album.owner?.name, album.owner?.email),
          },
      ],
      'hidden': [
        for (final entry in shared.hidden) {'kind': entry.kind, 'id': entry.id, 'name': entry.name},
      ],
    });
  }

  /// Of a shared album: whose it is, and who is in it. With a photo of it: who added that, or who wrote a comment
  /// on it. `isOwn`: this account did
  Map<String, Object?> _about(String id, String? asset, int? comment) {
    final album = shared.require(_folderOf(id) ?? -1);
    final names = {
      for (final person in album.people) ?person.id: (name: person.name, email: person.email),
      if (album.owner case (id: final int id, :final email, :final name)) id: (name: name, email: email),
    };
    final entry = asset == null ? null : DrimeServer._entryId(asset);
    final photo = album.photos.where((photo) => photo.entry.id == entry).firstOrNull;
    if (asset != null && photo == null) {
      throw const DrimeException(404, 'This photo is no longer in the album.');
    }
    var person = photo?.writer ?? (album.isMine ? _account!.id : album.owner?.id);
    if (comment != null) {
      final said = talk.of(album.folder).where((other) => other.id == comment).firstOrNull;
      if (said == null) {
        throw const DrimeException(404, 'This comment is no longer there.');
      }
      if (said.user != null) {
        names.putIfAbsent(said.user!, () => (name: said.name, email: ''));
      }
      person = said.user;
    }
    return {
      'folder': album.folder,
      'album': album.name,
      'photo': photo?.entry.id,
      'isOwn': person == _account!.id,
      'person': comment != null && person == null
          ? null
          : person == null && !album.isMine
          ? _who(null, album.owner?.name, album.owner?.email)
          : _who(person, names[person]?.name, names[person]?.email),
    };
  }

  /// What the page "Share album" asks and does. `album`: one of the library or a shared one
  Future<void> _share(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final id = '${body['album']}';
    final action = body['action'] as String? ?? 'show';
    if (action == 'stop') {
      _cancelled.add('${body['job']}');
      return DrimeServer._reply(request, const <String, Object?>{});
    }
    if (action == 'copy') {
      return _copyAlbum(request, _albumWith(id), body);
    }
    if (action == 'add') {
      final folder = _folderOf(id) ?? (throw const DrimeException(404, 'This shared album is no longer available.'));
      return _addWithProgress(request, folder, (body['ids'] as List).cast<String>());
    }
    if (action == 'create') {
      final album = await shared.create('${body['name']}');
      return DrimeServer._reply(request, _shareState(sharedId(album)));
    }
    if (action == 'refresh') {
      final before = shared.revision;
      await shared.refresh(force: body['force'] == true);
      return DrimeServer._reply(request, {'problem': shared.problem, 'changed': shared.revision != before});
    }
    if (const {'activity', 'talk', 'like', 'comment', 'uncomment'}.contains(action)) {
      return _talk(request, action, body);
    }
    if (action == 'removable') {
      final album = shared.require(_folderOf(id) ?? 0);
      return DrimeServer._reply(request, {
        'ids': [
          for (final photo in album.photos)
            if (shared.mayRemove(album, photo.entry.id)) DrimeServer.assetId(photo.entry.id),
        ],
      });
    }
    final album = switch (_folderOf(id)) {
      final folder? => shared.require(folder),
      null => shared.copyOf(id),
    };
    Map<String, Object?> extra = const {};
    if (action != 'show') {
      final folder = (album ?? (throw const DrimeException(404, 'This shared album is no longer available.'))).folder;
      switch (action) {
        case 'invite':
          extra = {'isListed': await shared.invite(folder, '${body['email']}', canEdit: body['canEdit'] == true)};
        case 'permit':
          await shared.setPermission(folder, _userOf('${body['person']}'), canEdit: body['canEdit'] == true);
        case 'permitAll':
          await shared.setGuestsAdd(folder, canEdit: body['canEdit'] == true);
        case 'remove':
          await shared.removePerson(folder, _userOf('${body['person']}'));
        case 'end':
          await shared.stopSharing(folder);
        case 'link':
          await shared.setLink(
            folder,
            password: body['password'] as String?,
            expires: DateTime.tryParse('${body['expires'] ?? ''}'),
            download: body['download'] != false,
          );
        case 'unlink':
          await shared.removeLink(folder);
        default:
          throw const DrimeException(400, 'Unknown.');
      }
    } else if (album != null && album.isMine) {
      try {
        await shared.readLink(album.folder);
      } on DrimeException {
        // shows what is known
      }
    }
    return DrimeServer._reply(request, {...extra, ..._shareState(id)});
  }

  Map<String, Object?> _shareState(String id) {
    final folder = _folderOf(id);
    final album = folder == null ? shared.copyOf(id) : shared.album(folder);
    final missing = folder == null ? _missing(_albumWith(id), album) : const <DrimeItem>[];
    return {
      'album': album == null ? null : sharedId(album),
      'name': album?.name,
      'isMine': album?.isMine ?? true,
      'arePeopleKnown': album?.arePeopleKnown ?? true,
      'letsAdd': album?.letsAdd ?? false,
      'copying': _copying?.album == id ? _copying!.job : null,
      'people': [
        for (final person in album?.people ?? const <SharedPerson>[])
          {
            'id': _personId(person.id, person.email),
            'number': person.id,
            'email': person.email,
            'name': person.name ?? person.email,
            'canEdit': person.canEdit,
          },
      ],
      'link': album?.link == null
          ? null
          : {
              'url': album!.link!.url,
              'download': album.link!.download,
              'expires': album.link!.expires?.toIso8601String(),
              'isLocked': album.link!.isLocked,
            },
      'photos': album?.photos.length,
      'missing': missing.length,
      'bytes': missing.expand(_files).fold<int>(0, (sum, file) => sum + file.size),
    };
  }

  List<DrimeItem> _missing(DrimeSet album, SharedAlbum? copy) => [
    for (final item in _in(album))
      if (!(copy?.copied.contains(item.entry.id) ?? false)) item,
  ];

  /// Copies what is missing of an album of the library. A line per step: `done` and `total`; at the end the state, or
  /// `error`. What is copied stays copied: the next try adds only the rest. After a cancel, or when nothing is in the
  /// shared album, there is only an `error`, so that it isn't shared. One album at a time: who asks for the one that is
  /// being copied hears how that goes on.
  Future<void> _copyAlbum(HttpRequest request, DrimeSet album, Map<String, dynamic> body) async {
    final running = _copying;
    if (running != null && running.album != album.id) {
      throw const DrimeException(409, 'Another album is being copied. Please wait until it is done.');
    }
    final copying =
        running ?? _CopyingAlbum(album: album.id, job: '${body['job']}', lines: StreamController.broadcast());
    final response = _lines(request);
    void line(Map<String, Object?> data) => response.write('${jsonEncode(data)}\n');
    line(copying.last);
    final heard = copying.lines.stream.listen(line);
    if (running == null) {
      _copying = copying;
      unawaited(_copyMissing(copying, album, isPlain: body['isPlain'] == true));
    }
    await copying.end.future;
    await heard.cancel();
    line(copying.last);
    await response.close();
  }

  /// Goes on when nobody listens any more.
  Future<void> _copyMissing(_CopyingAlbum copying, DrimeSet album, {required bool isPlain}) async {
    final job = copying.job;
    void check() {
      if (_cancelled.contains(job)) {
        throw const DrimeException(DrimeException.cancelled, 'Cancelled.');
      }
    }

    final waiting = Timer.periodic(heartbeat, (_) => copying.lines.add(const {}));
    Map<String, Object?> result;
    try {
      // before anything is made: does it fit?
      final bytes = _missing(
        album,
        shared.copyOf(album.id),
      ).expand(_files).fold<int>(0, (sum, file) => sum + file.size);
      final usage = await api.usage();
      if (usage != null && bytes > usage.total - usage.used) {
        throw const DrimeException(507, 'Your Drime storage is full.');
      }
      check();
      final copy = await shared.folderFor(album.id, '${album['name'] ?? ''}', isPlain: isPlain);
      final missing = _missing(album, copy);
      final sources = <SharedSource>[];
      for (final item in missing) {
        check();
        sources.add(await _source(item));
      }
      var error = '';
      if (sources.isNotEmpty) {
        final result = await shared.add(
          copy.folder,
          sources,
          isPlain: isPlain,
          progress: (done) {
            check();
            copying.lines.add(copying.last = {'done': done, 'total': sources.length});
          },
          check: check,
        );
        check();
        if (result.failed > 0) {
          error = '${result.done} of ${sources.length} added. ${result.reason ?? ''}'.trim();
        }
      }
      if (shared.album(copy.folder)?.photos.isEmpty ?? true) {
        // maybe only not read yet
        await shared.refresh(force: true);
        if (shared.album(copy.folder)?.photos.isEmpty ?? true) {
          throw DrimeException(409, 'Nothing is in the shared album, so it was not shared. $error'.trim());
        }
      }
      check();
      result = {'state': _shareState(album.id), if (error.isNotEmpty) 'error': error};
      (result['state']! as Map)['copying'] = null;
    } catch (error) {
      result = _problem(error);
    }
    waiting.cancel();
    _cancelled.remove(job);
    _copying = null;
    copying
      ..last = result
      ..end.complete();
    await copying.lines.close();
  }
}

/// An album of the library that is being copied into a shared one
class _CopyingAlbum {
  final String album;
  final String job;
  final StreamController<Map<String, Object?>> lines;
  final Completer<void> end = Completer();

  /// How far it is; at the end what came of it
  Map<String, Object?> last = const {};

  _CopyingAlbum({required this.album, required this.job, required this.lines});
}
