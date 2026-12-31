part of 'drime_server.dart';

const _timeline = 'timeline';
const _locked = 'locked';

/// The photos, albums and memories as Immich's app wants them, and what the person changes about them
extension _Photos on DrimeServer {
  static final _uuid = RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
  static final _day = RegExp(r'^00000000-0000-4000-8002-(\d{8})(\d{4})$');

  DrimeNotes get _notes => library.notes;

  // Reading

  String _visibility(DrimeItem item) => item.isMotion
      ? 'hidden'
      : item.isHidden
      ? _locked
      : _timeline;

  /// When it was taken: as the person corrected it, else as this phone or Drime says
  DateTime _taken(DrimeItem item) => switch (_notes.photo(item.entry, 'taken')) {
    final String said => DateTime.tryParse(said)?.toUtc() ?? library.takenOf(item).toUtc(),
    _ => library.takenOf(item).toUtc(),
  };

  /// The time zone the person gave with the date
  Duration? _zone(DrimeItem item) {
    final said = _notes.photo(item.entry, 'taken');
    final zone = said is String ? RegExp(r'([+-])(\d\d):(\d\d)$').firstMatch(said) : null;
    return zone == null
        ? null
        : Duration(hours: int.parse(zone[2]!), minutes: int.parse(zone[3]!)) * (zone[1] == '-' ? -1 : 1);
  }

  static String _zoneText(Duration zone) {
    String two(int number) => '${number.abs()}'.padLeft(2, '0');
    return '${zone.isNegative ? '-' : '+'}${two(zone.inHours)}:${two(zone.inMinutes.remainder(60))}';
  }

  /// The time on the clock where it was taken (as far as the person said) or else where the phone is, written as if it
  /// were UTC
  DateTime _clock(DrimeItem item) {
    final taken = _taken(item);
    final zone = _zone(item);
    final there = zone == null ? taken.toLocal() : taken.add(zone);
    return DateTime.utc(there.year, there.month, there.day, there.hour, there.minute, there.second, there.millisecond);
  }

  /// As the person said, else as the file says
  ({double latitude, double longitude})? _place(DrimeItem item) => switch (_notes.photo(item.entry, 'place')) {
    [final num latitude, final num longitude] => (latitude: latitude.toDouble(), longitude: longitude.toDouble()),
    _ when item.entry.id < 0 => _smart?.placeOf(item.entry.id),
    _ => switch (details.of(item.entry)) {
      DrimeDetails(:final latitude?, :final longitude?) => (latitude: latitude, longitude: longitude),
      _ => null,
    },
  };

  bool _isFavorite(DrimeItem item) => _notes.photo(item.entry, 'favorite') == true;

  /// Not of hidden and deleted photos, and one photo alone is no stack
  Map<int, String> _stackOf() => {
    for (final stack in _notes.sets(DrimeNotes.stacks))
      if (_in(stack) case final photos when photos.length > 1)
        for (final item in photos) item.entry.id: stack.id,
  };

  Map<String, Object?> _asset(DrimeItem item, String owner, Map<int, String> stackOf) {
    final taken = _taken(item);
    final read = details.of(item.entry);
    final edit = _editOf(item.entry);
    final size = _sizeOf(item.entry);
    return {
      'id': _Smart._assetId(item),
      'ownerId': owner,
      'checksum': item.checksum,
      'originalFileName': item.entry.name,
      'type': item.isVideo ? 'VIDEO' : 'IMAGE',
      'createdAt': (item.entry.createdAt ?? taken).toIso8601String(),
      'fileCreatedAt': taken.toIso8601String(),
      'fileModifiedAt': (item.entry.lastModified ?? taken).toIso8601String(),
      'localDateTime': _clock(item).toIso8601String(),
      'deletedAt': item.isTrashed ? (item.entry.deletedAt ?? taken).toIso8601String() : null,
      'duration': read?.duration?.inMilliseconds,
      'height': size?.height,
      'width': size?.width,
      'isEdited': edit != null,
      'isFavorite': _isFavorite(item),
      'libraryId': null,
      'livePhotoVideoId': item.motionId == null ? null : DrimeServer.assetId(item.motionId!),
      'stackId': stackOf[item.entry.id],
      'thumbhash': edit?.thumbHash(_editedNote(item.entry)?.hash),
      'visibility': _visibility(item),
    };
  }

  static const _exifFields = [
    'city',
    'country',
    'description',
    'exifImageHeight',
    'exifImageWidth',
    'exposureTime',
    'fNumber',
    'focalLength',
    'fps',
    'iso',
    'latitude',
    'lensModel',
    'longitude',
    'make',
    'model',
    'orientation',
    'profileDescription',
    'projectionType',
    'rating',
    'state',
    'timeZone',
  ];

  Map<String, Object?> _exif(DrimeItem item) {
    final place = _place(item);
    final read = details.of(item.entry);
    final name = place == null ? null : places?.find(place.latitude, place.longitude);
    return {
      for (final key in _exifFields) key: null,
      'assetId': DrimeServer.assetId(item.entry.id),
      'dateTimeOriginal': _taken(item).toIso8601String(),
      // that of the clock above, so that the app shows the same time everywhere
      'timeZone': 'UTC${_zoneText(_zone(item) ?? _taken(item).toLocal().timeZoneOffset)}',
      'modifyDate': item.entry.lastModified?.toIso8601String(),
      'fileSizeInByte': item.entry.size,
      'description': _notes.photo(item.entry, 'description'),
      'rating': _notes.photo(item.entry, 'rating'),
      'latitude': place?.latitude,
      'longitude': place?.longitude,
      'city': name?.city,
      'country': name?.country,
      'exifImageHeight': read?.height,
      'exifImageWidth': read?.width,
      'make': read?.make,
      'model': read?.model,
      'lensModel': read?.lens,
      'fNumber': read?.aperture,
      'exposureTime': read?.exposureText,
      'focalLength': read?.focalLength,
      'iso': read?.iso,
    };
  }

  /// As the calls answer it that are not part of the sync
  Future<Map<String, Object?>> _full(DrimeItem item) async {
    final asset = _asset(item, DrimeServer.userId((await _me()).id), _stackOf());
    return {
      ...asset..removeWhere((key, _) => key == 'stackId' || key == 'deletedAt'),
      'exifInfo': _exif(item)..remove('assetId'),
      'hasMetadata': true,
      'isArchived': false,
      'isOffline': false,
      'isTrashed': item.isTrashed,
      'originalMimeType': item.entry.mime ?? DrimeMedia.mime(item.entry.name),
      'originalPath': [?item.folder, item.entry.name].join('/'),
      'updatedAt': asset['fileModifiedAt'],
    };
  }

  /// What can be shown anywhere in the app
  bool _isOpen(DrimeItem item) => !item.isTrashed && !item.isHidden && !item.isMotion;

  /// Photos of an album. Hidden ones are only in the locked folder.
  List<DrimeItem> _in(DrimeSet set) => [
    for (final entry in library.membersOf(set))
      if (library.item(entry) case final item? when _isOpen(item)) item,
  ];

  DrimeItem? _cover(DrimeSet album, List<DrimeItem> photos) {
    final chosen = library.coverOf(album);
    return photos.where((item) => item.entry.id == chosen).firstOrNull ??
        photos.fold<DrimeItem?>(null, (best, item) => best == null || _taken(item).isAfter(_taken(best)) ? item : best);
  }

  Map<String, Object?> _album(DrimeSet album, List<DrimeItem> photos) => {
    'id': album.id,
    'name': album['name'] ?? '',
    'description': album['description'] ?? '',
    'createdAt': album.created.toIso8601String(),
    'updatedAt': album.changed.toIso8601String(),
    // Comments on shared albums don't exist here. The field says instead whether the album is kept out of All Photos,
    // so the choice reaches the app with the album itself.
    'isActivityEnabled': album['excluded'] == true,
    'isPinned': album['pinned'] == true,
    'order': album['order'] ?? 'desc',
    'thumbnailAssetId': switch (_cover(album, photos)) {
      null => null,
      final item => DrimeServer.assetId(item.entry.id),
    },
  };

  Future<Map<String, Object?>> _fullAlbum(DrimeSet album) async {
    final photos = _in(album);
    final synced = _album(album, photos);
    return {
      for (final key in ['id', 'description', 'createdAt', 'updatedAt', 'isActivityEnabled', 'isPinned', 'order'])
        key: synced[key],
      'albumName': synced['name'],
      'albumThumbnailAssetId': synced['thumbnailAssetId'],
      'albumUsers': [
        {'role': 'owner', 'user': _person(await _me())},
      ],
      'assetCount': photos.length,
      'hasSharedLink': false,
      'shared': false,
    };
  }

  static Map<String, Object?> _person(DrimeAccount account) {
    final user = DrimeServer._userJson(account);
    return {
      for (final key in ['id', 'email', 'name', 'avatarColor', 'profileChangedAt', 'profileImagePath']) key: user[key],
    };
  }

  // Memories

  /// Photos of an album the person left out of All Photos are not picked by the app either.
  Set<int> _leftOut() => {
    for (final album in _notes.sets(DrimeNotes.albums))
      if (album['excluded'] == true) ...library.membersOf(album),
  };

  /// One for every earlier year that has photos of this day
  Map<String, ({Map<String, Object?> json, List<String> photos})> _memories(String owner) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final leftOut = _leftOut();
    final years = <int, List<DrimeItem>>{};
    for (final item in library.items) {
      final clock = _clock(item);
      if (clock.month == today.month && clock.day == today.day && clock.year < today.year && clock.year > 1970) {
        if (_isOpen(item) && _visibility(item) == _timeline && !leftOut.contains(item.entry.id)) {
          (years[clock.year] ??= []).add(item);
        }
      }
    }
    String two(int number) => '$number'.padLeft(2, '0');
    final day = '${today.year}${two(today.month)}${two(today.day)}';
    return {
      for (final MapEntry(key: year, value: photos) in years.entries)
        if ('00000000-0000-4000-8002-$day$year' case final id)
          id: (
            json: {
              'id': id,
              'ownerId': owner,
              'type': 'on_this_day',
              'data': {'year': year},
              'memoryAt': DateTime.utc(year, today.month, today.day).toIso8601String(),
              'showAt': DateTime.utc(today.year, today.month, today.day).toIso8601String(),
              'hideAt': DateTime.utc(today.year, today.month, today.day, 23, 59, 59).toIso8601String(),
              'createdAt': today.toUtc().toIso8601String(),
              'updatedAt': today.toUtc().toIso8601String(),
              'deletedAt': null,
              'isSaved': false,
              'seenAt': _seen[id],
            },
            photos: [
              for (final item in photos..sort((a, b) => _taken(a).compareTo(_taken(b))))
                DrimeServer.assetId(item.entry.id),
            ],
          ),
    };
  }

  // Changing

  List<DrimeItem> _items(Object? ids) => [
    for (final id in (ids as List? ?? const []).whereType<String>())
      if (DrimeServer._entryId(id) case final entry?) ?library.item(entry),
  ];

  /// A picture and its motion are hidden as one.
  Iterable<DrimeEntry> _files(DrimeItem item) => [
    item.entry,
    if (item.motionId case final motion?) ?library.entry(motion),
  ];

  /// With its edited pictures and the other files with the same content
  Iterable<DrimeEntry> _allFiles(DrimeItem item) => [
    ..._files(item),
    for (final copy in item.copies) ..._files(copy),
    ?library.editedFile(item.entry.id),
    ...library.oldEditedFiles(item.entry.id),
  ];

  Future<void> _change(List<DrimeItem> items, Map<String, dynamic> body) async {
    if (items.any((item) => item.isHidden) && !_isUnlocked) {
      throw const DrimeException(401, 'The locked folder is locked.');
    }
    await library.edit((now) {
      for (final item in items) {
        void note(String field, Object? value) => _notes.setPhoto(item.entry, field, value, now);
        if (body['isFavorite'] case final bool favorite) {
          note('favorite', favorite);
        }
        switch (body['visibility']) {
          case _locked:
            for (final file in _allFiles(item)) {
              library.hidden.set(file, true, now);
            }
          case String() when item.isHidden:
            for (final file in _allFiles(item)) {
              library.hidden.set(file, false, now);
            }
        }
        for (final field in ['description', 'rating']) {
          if (body.containsKey(field)) {
            note(field, body[field]);
          }
        }
        if (body['dateTimeOriginal'] case final String taken when DateTime.tryParse(taken) != null) {
          note('taken', taken);
        }
        if (body['dateTimeRelative'] case final num minutes) {
          final taken = _taken(item).add(Duration(minutes: minutes.toInt()));
          final zone = _zone(item);
          note(
            'taken',
            zone == null
                ? taken.toIso8601String()
                : '${taken.add(zone).toIso8601String().replaceFirst('Z', '')}${_zoneText(zone)}',
          );
        }
        if ((body['latitude'], body['longitude']) case (final num latitude, final num longitude)) {
          note('place', [latitude, longitude]);
        }
      }
    });
  }

  // Calls

  /// false: it is none of these
  Future<bool> _photoCall(HttpRequest request, String method, List<String> path) async {
    switch ((method, path)) {
      case ('PATCH' || 'PUT', ['assets']):
        final body = await DrimeServer._body(request);
        await _change(_items(body['ids']), body);
        await DrimeServer._noContent(request);
      case ('PATCH' || 'PUT', ['assets', final id]) when DrimeServer._entryId(id) != null:
        final items = _items([id]);
        await _change(items, await DrimeServer._body(request));
        await _answerAsset(request, id);
      case ('GET', ['assets', final id]) when DrimeServer._entryId(id) != null:
        _visible(DrimeServer._entryId(id)!);
        await _answerAsset(request, id);
      case ('DELETE', ['assets']):
        final body = await DrimeServer._body(request);
        final items = _items(body['ids']);
        if (items.any((item) => item.isHidden) && !_isUnlocked) {
          throw const DrimeException(401, 'The locked folder is locked.');
        }
        // For good only what the person sees in the trash. Everything else goes there first, whatever was asked for.
        final trashed = items.where((item) => item.isTrashed).map((item) => item.entry.id).toList();
        await library.trash(items.where((item) => !item.isTrashed).map((item) => item.entry.id));
        if (body['force'] == true) {
          await library.erase(trashed);
        }
        await DrimeServer._noContent(request);
      case ('POST', ['trash', 'restore', 'assets']):
        final items = _items((await DrimeServer._body(request))['ids']).where((item) => item.isTrashed).toList();
        if (items.any((item) => item.isHidden) && !_isUnlocked) {
          throw const DrimeException(401, 'The locked folder is locked.');
        }
        await library.restore(items.map((item) => item.entry.id));
        await DrimeServer._reply(request, {'count': items.length});

      case ('GET', ['albums']):
        await DrimeServer._reply(request, [
          for (final album in _notes.sets(DrimeNotes.albums)) await _fullAlbum(album),
        ]);
      case ('POST', ['albums']):
        final body = await DrimeServer._body(request);
        final name = '${body['albumName'] ?? ''}'.trim();
        late final String id;
        await library.edit((now) {
          id = _notes.create(DrimeNotes.albums, now).id;
          _notes.setField(DrimeNotes.albums, id, 'name', name.isEmpty ? 'Untitled' : name, now);
          if (body['description'] case final String description) {
            _notes.setField(DrimeNotes.albums, id, 'description', description, now);
          }
          for (final item in _items(body['assetIds'])) {
            library.setMember(DrimeNotes.albums, id, item.entry.id, true, now);
          }
        });
        await DrimeServer._reply(request, await _fullAlbum(_albumWith(id)), status: HttpStatus.created);
      case ('PUT', ['albums', 'assets']):
        final body = await DrimeServer._body(request);
        for (final id in (body['albumIds'] as List? ?? const []).cast<String>()) {
          await _members(DrimeNotes.albums, _albumWith(id), body['assetIds'], true);
        }
        await DrimeServer._reply(request, {'success': true});
      case ('GET', ['albums', final id]):
        await DrimeServer._reply(request, await _fullAlbum(_albumWith(id)));
      case ('PATCH' || 'PUT', ['albums', final id]):
        final album = _albumWith(id);
        final body = await DrimeServer._body(request);
        await library.edit((now) {
          void set(String field, Object? value) => _notes.setField(DrimeNotes.albums, album.id, field, value, now);
          if (body['albumName'] case final String name when name.trim().isNotEmpty) {
            set('name', name.trim());
          }
          for (final (key, field) in [('description', 'description'), ('order', 'order'), ('isPinned', 'pinned')]) {
            if (body.containsKey(key)) {
              set(field, body[key]);
            }
          }
          if (body['albumThumbnailAssetId'] case final String cover) {
            set('cover', DrimeServer._entryId(cover));
          }
          if (body['isActivityEnabled'] case final bool excluded) {
            set('excluded', excluded);
          }
        });
        await DrimeServer._reply(request, await _fullAlbum(_albumWith(id)));
      case ('DELETE', ['albums', final id]):
        final album = _albumWith(id);
        await library.edit((now) => _notes.setField(DrimeNotes.albums, album.id, 'deleted', true, now));
        await DrimeServer._noContent(request);
      case ('PUT' || 'DELETE', ['albums', final id, 'assets']):
        final body = await DrimeServer._body(request);
        await DrimeServer._reply(
          request,
          await _members(DrimeNotes.albums, _albumWith(id), body['ids'], method == 'PUT'),
        );

      case ('POST', ['stacks']):
        final items = _items((await DrimeServer._body(request))['assetIds']);
        if (items.length < 2) {
          throw const DrimeException(400, 'A stack needs two photos.');
        }
        late final String id;
        await library.edit((now) {
          // a photo is in one stack only: those it was in become part of the new one
          final entries = {for (final item in items) item.entry.id};
          for (final old in _notes.sets(DrimeNotes.stacks)) {
            final members = library.membersOf(old);
            if (members.any(entries.contains)) {
              entries.addAll(members);
              _notes.setField(DrimeNotes.stacks, old.id, 'deleted', true, now);
            }
          }
          id = _notes.create(DrimeNotes.stacks, now).id;
          _notes.setField(DrimeNotes.stacks, id, 'cover', items.first.entry.id, now);
          for (final entry in entries) {
            library.setMember(DrimeNotes.stacks, id, entry, true, now);
          }
        });
        final stack = _notes.set(DrimeNotes.stacks, id)!;
        await DrimeServer._reply(request, {
          'id': id,
          'primaryAssetId': DrimeServer.assetId(items.first.entry.id),
          'assets': [for (final item in _in(stack)) await _full(item)],
        }, status: HttpStatus.created);
      case ('DELETE', ['stacks']):
        final ids = ((await DrimeServer._body(request))['ids'] as List? ?? const []).cast<String>();
        await library.edit((now) {
          for (final id in ids) {
            if (_notes.set(DrimeNotes.stacks, id) != null) {
              _notes.setField(DrimeNotes.stacks, id, 'deleted', true, now);
            }
          }
        });
        await DrimeServer._noContent(request);

      case ('PATCH' || 'PUT', ['memories', final id]) when _day.hasMatch(id):
        if ((await DrimeServer._body(request))['seenAt'] case final String seen) {
          _seen[id] = seen;
          await _save();
        }
        final owner = DrimeServer.userId((await _me()).id);
        final memory = _memories(owner)[id];
        if (memory == null) {
          throw const DrimeException(404, 'This memory is over.');
        }
        await DrimeServer._reply(request, {...memory.json, 'assets': const <Object>[]});

      case ('GET', ['view', 'folder', 'unique-paths']):
        await DrimeServer._reply(
          request,
          {
            for (final item in library.items)
              if (_isOpen(item)) ...item.folders,
          }.where((folder) => folder.isNotEmpty).toList()..sort(),
        );
      case ('GET', ['view', 'folder']):
        final folder = (request.uri.queryParameters['path'] ?? '').replaceAll(RegExp(r'^/+|/+$'), '');
        await DrimeServer._reply(request, [
          for (final item in library.items)
            if (_isOpen(item) && item.folders.contains(folder)) await _full(item),
        ]);
      case ('POST', ['search', 'metadata']):
        await _search(request);
      case ('POST', ['search', 'smart']):
        await _search(request, isSmart: true);
      case ('GET', ['search', 'suggestions']):
        await DrimeServer._reply(request, _suggest(request.uri.queryParameters));
      default:
        return false;
    }
    return true;
  }

  DrimeSet _albumWith(String id) =>
      (_uuid.hasMatch(id) ? _notes.set(DrimeNotes.albums, id) : null) ??
      (throw const DrimeException(404, 'This album is no longer there.'));

  Future<void> _answerAsset(HttpRequest request, String id) async {
    final item = _items([id]).firstOrNull;
    if (item == null) {
      throw const DrimeException(404, 'Not in the library.');
    }
    await DrimeServer._reply(request, await _full(item));
  }

  Future<List<Map<String, Object?>>> _members(String kind, DrimeSet set, Object? ids, bool isIn) async {
    final before = library.membersOf(set);
    final answers = <Map<String, Object?>>[];
    final changes = <int>[];
    for (final id in (ids as List? ?? const []).whereType<String>()) {
      final item = _items([id]).firstOrNull;
      final error = item == null
          ? 'not_found'
          : before.contains(item.entry.id) == isIn
          ? (isIn ? 'duplicate' : 'not_found')
          : null;
      if (error == null) {
        changes.add(item!.entry.id);
      }
      answers.add({'id': id, 'success': error == null, 'error': ?error});
    }
    if (changes.isNotEmpty) {
      await library.edit((now) {
        for (final entry in changes) {
          library.setMember(kind, set.id, entry, isIn, now);
        }
      });
    }
    return answers;
  }

  // Search

  /// The countries, towns and cameras there are photos of, narrowed by those already chosen
  List<String> _suggest(Map<String, String> query) {
    final field = switch (query['type']) {
      'camera-make' => 'make',
      'camera-model' => 'model',
      'camera-lens-model' => 'lensModel',
      final type => type,
    };
    final names = <String>{};
    _smart?.settle();
    for (final item in _everywhere) {
      if (!_isOpen(item)) {
        continue;
      }
      final exif = _exif(item);
      if (['country', 'state', 'make', 'model'].every((key) => query[key] == null || query[key] == exif[key])) {
        if (exif[field] case final String name) {
          names.add(name);
        }
      }
    }
    return names.toList()..sort();
  }

  /// The newest first, or with [isSmart] what fits the sentence, or another photo, best
  Future<List<DrimeItem>> _find(Map<String, dynamic> body, {bool isSmart = false}) async {
    _smart?.settle();
    final inAlbum = {for (final album in _notes.sets(DrimeNotes.albums)) ...library.membersOf(album)};
    // a day as the person sees it here, to compare with the clock where the photo was taken
    DateTime? date(String key) => switch (DateTime.tryParse('${body[key] ?? ''}')?.toLocal()) {
      final day? => DateTime.utc(day.year, day.month, day.day, day.hour, day.minute, day.second, day.millisecond),
      null => null,
    };
    final after = date('takenAfter');
    final before = date('takenBefore');
    bool has(Object? text, String key) {
      final wanted = body[key];
      return wanted is! String || wanted.isEmpty || '${text ?? ''}'.toLowerCase().contains(wanted.toLowerCase());
    }

    final people = (body['personIds'] as List? ?? const []).cast<String>();
    final withPeople = people.isEmpty ? null : _photosOf(people);
    Future<Set<int>?> ofKind(String key) async {
      final kinds = (body[key] as List? ?? const []).cast<String>();
      if (kinds.isEmpty) {
        return null;
      }
      final all = await _kinds();
      return {for (final kind in kinds) ...?all[PhotoKind.values.asNameMap()[kind]]};
    }

    final ofKinds = await ofKind('kinds');
    final notOfKinds = await ofKind('notKinds');
    final written = SmartStore.fold('${body['ocr'] ?? ''}').trim();
    final texts = written.isEmpty ? const <int, String>{} : _smart?.store.texts ?? const {};
    Map<int, double>? scores;
    if (isSmart) {
      final sentence = '${body['query'] ?? ''}';
      final like = _photoOf('${body['queryAssetId'] ?? ''}');
      final vector = like == null ? null : _smart?.store.vector(like);
      scores = sentence.trim().isNotEmpty
          ? await _fitting(sentence)
          : vector == null
          ? const {}
          // pictures are closer to each other than to a sentence
          : _smart!.store.like(vector, minimum: 0.6, window: 1);
    }

    // these are chosen from what `_suggest` offers
    final chosen = {
      for (final key in ['country', 'state', 'city', 'make', 'model', 'lensModel'])
        if (body[key] != null) key: body[key],
    };
    bool isChosen(DrimeItem item) {
      if (chosen.isEmpty) {
        return true;
      }
      final exif = _exif(item);
      return chosen.entries.every((field) => exif[field.key] == field.value);
    }

    final found = [
      // there are no tags
      if ((body['tagIds'] as List? ?? const []).isEmpty)
        for (final item in _everywhere)
          if (_isOpen(item) &&
              (scores == null || scores.containsKey(item.entry.id)) &&
              (withPeople == null || withPeople.contains(item.entry.id)) &&
              (written.isEmpty || (texts[item.entry.id]?.contains(written) ?? false)) &&
              _visibility(item) == (body['visibility'] ?? _timeline) &&
              has(item.entry.name, 'originalFileName') &&
              has(_notes.photo(item.entry, 'description'), 'description') &&
              (body['type'] == null || body['type'] == (item.isVideo ? 'VIDEO' : 'IMAGE')) &&
              (body['isFavorite'] == null || body['isFavorite'] == _isFavorite(item)) &&
              (ofKinds == null || ofKinds.contains(item.entry.id)) &&
              !(notOfKinds?.contains(item.entry.id) ?? false) &&
              (body['isNotInAlbum'] != true || !inAlbum.contains(item.entry.id)) &&
              (body['rating'] == null || body['rating'] == _notes.photo(item.entry, 'rating')) &&
              (after == null || !_clock(item).isBefore(after)) &&
              (before == null || !_clock(item).isAfter(before)) &&
              isChosen(item))
            item,
    ]..sort((a, b) => _taken(b).compareTo(_taken(a)));
    if (scores case final scores?) {
      // said somewhere: the newest first; the others by how much they look like it
      double score(DrimeItem item) => switch (scores[item.entry.id]!) {
        >= 1 => 1,
        final score => score,
      };
      mergeSort(found, compare: (a, b) => score(b).compareTo(score(a)));
    }
    return found;
  }

  /// The IDs of what fits every one of these searches, for smart albums. Without any it is nothing.
  Future<void> _findAll(HttpRequest request) async {
    final all = ((await DrimeServer._body(request))['all'] as List? ?? const []).cast<Map<String, dynamic>>();
    List<String>? ids;
    for (final filter in all) {
      final found = {for (final item in await _find(filter)) _Smart._assetId(item)};
      ids = ids == null ? found.toList() : ids.where(found.contains).toList();
    }
    await DrimeServer._reply(request, {'ids': ids ?? const <String>[]});
  }

  Future<void> _search(HttpRequest request, {bool isSmart = false}) async {
    final body = await DrimeServer._body(request);
    final found = await _find(body, isSmart: isSmart);
    final size = max(1, (body['size'] as num? ?? 250).toInt());
    final page = max(1, (body['page'] as num? ?? 1).toInt());
    final shown = found.skip((page - 1) * size).take(size);
    await DrimeServer._reply(request, {
      'assets': {
        'count': shown.length,
        'items': [for (final item in shown) await _full(item)],
        'nextCursor': null,
        'nextPage': found.length > page * size ? '${page + 1}' : null,
      },
    });
  }
}
