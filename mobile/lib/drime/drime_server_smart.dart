part of 'drime_server.dart';

/// People, text in pictures and search by what is on a picture, from what this phone saw in them ([SmartIndex])
extension _Smart on DrimeServer {
  static final _personId = RegExp(
    // those that came from an iPhone begin with a word
    r'^([0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}|person-[0-9A-Za-z-]{1,90})$',
  );

  void _openSmart() {
    final account = _account;
    if (_smart == null && account != null) {
      _smart = smart?.call(this, account.id)?..changed = _tellChange;
    }
  }

  /// What was seen, and the names somebody gave, stay on the phone for the next sign-in to the same account.
  Future<void> _closeSmart() async {
    final closing = _smart;
    _smart = null;
    await closing?.close();
    if (_portraits.existsSync()) {
      await _portraits.delete(recursive: true);
    }
  }

  Map<String, Object?> _personJson(KnownPerson person) => {
    'id': person.id,
    'name': person.name,
    'birthDate': person.birthDate?.toIso8601String().substring(0, 10),
    'isHidden': person.isHidden,
    'isFavorite': person.isFavorite,
    'updatedAt': person.changed.toIso8601String(),
  };

  Map<String, Object?> _personAnswer(KnownPerson person) => {
    ..._personJson(person),
    'thumbnailPath': '',
    'otherPeople': const <Object>[],
    'sharedBy': const <Object>[],
    'sharedWith': const <Object>[],
  };

  /// The library and the photos that are only on this phone
  Iterable<DrimeItem> get _everywhere => library.items.followedBy(_smart?.phoneItems ?? const []);

  static String _assetId(DrimeItem item) =>
      item.entry.id < 0 ? SmartIndex.phoneId(item.checksum) : DrimeServer.assetId(item.entry.id);

  DrimeItem? _itemOf(int? entry) => switch (entry) {
    null => null,
    < 0 => _smart?.itemOf(entry),
    _ => library.item(entry),
  };

  int? _photoOf(String id) => DrimeServer._entryId(id) ?? _smart?.phoneEntry(id);

  /// Photos came to the phone or left it, or their content was read.
  Future<void> _phoneChanged() async {
    final smart = _smart;
    if (smart != null) {
      if (smart.settle()) {
        _tellChange();
      }
      unawaited(smart.run());
    }
  }

  /// Adds the people, their faces and the text on the pictures to what the app is told.
  void _addSmart(String owner, String faceType, void Function(String key, String type, Map<String, Object?> data) add) {
    final smart = _smart;
    if (smart == null) {
      return;
    }
    // (what was just backed up is told with the number it has in Drime)
    smart.settle();
    final items = {
      for (final item in _everywhere)
        if (_isOpen(item)) item.entry.id: item,
    };
    final faces = smart.store
        .faces(withVectors: false)
        .where((face) => face.person != null && items.containsKey(face.photo))
        .toList();
    final best = <String, KnownFace>{};
    for (final face in faces) {
      final other = best[face.person!];
      if (other == null || face.show > other.show) {
        best[face.person!] = face;
      }
    }
    for (final person in smart.store.people()) {
      if (best[person.id] case final face?) {
        add('person ${person.id}', 'PersonV1', {
          ..._personJson(person),
          'ownerId': owner,
          'createdAt': person.created.toIso8601String(),
          'color': null,
          'faceAssetId': _assetId(items[face.photo]!),
          'birthDate': person.birthDate == null ? null : '${_personJson(person)['birthDate']}T00:00:00.000Z',
        });
      }
    }
    for (final face in faces) {
      final id = DrimeServer._id(3, face.id);
      final read = details.of(items[face.photo]!.entry);
      final (width, height) = (read?.width ?? 10000, read?.height ?? 10000);
      add('face $id', faceType, {
        'id': id,
        'assetId': _assetId(items[face.photo]!),
        'personId': face.person,
        'imageWidth': width,
        'imageHeight': height,
        'boundingBoxX1': (face.x * width).round(),
        'boundingBoxY1': (face.y * height).round(),
        'boundingBoxX2': ((face.x + face.width) * width).round(),
        'boundingBoxY2': ((face.y + face.height) * height).round(),
        'sourceType': 'machine-learning',
        'isVisible': true,
        'deletedAt': null,
      });
    }
  }

  /// The lines of text on every picture that is shown
  Map<String, List<Map<String, Object?>>> _texts() {
    final lines = _smart?.store.lines() ?? const {};
    return {
      for (final item in library.items)
        if (lines[item.entry.id] case final lines? when _isOpen(item))
          DrimeServer.assetId(item.entry.id): [
            for (final (i, (:text, :corners, :score)) in lines.indexed)
              {
                'id': DrimeServer._id(4, item.entry.id * 256 + i),
                'assetId': DrimeServer.assetId(item.entry.id),
                for (var corner = 0; corner < 4; corner++) ...{
                  'x${corner + 1}': corners[2 * corner],
                  'y${corner + 1}': corners[2 * corner + 1],
                },
                'boxScore': score,
                'textScore': score,
                'text': text,
                'isVisible': true,
              },
          ],
    };
  }

  /// The text on a picture that the app shows: its pixels come as they are, and nothing of it is kept.
  Future<void> _readText(HttpRequest request) async {
    final size = request.uri.queryParameters;
    final (width, height) = (int.tryParse(size['width'] ?? '') ?? 0, int.tryParse(size['height'] ?? '') ?? 0);
    final smart = _smart;
    if (width < 1 || height < 1 || width > 4096 || height > 4096 || request.contentLength != 4 * width * height) {
      return DrimeServer._fail(request, HttpStatus.badRequest, 'Not a picture.');
    }
    if (smart == null) {
      return DrimeServer._fail(request, HttpStatus.conflict, 'This phone does not read text.');
    }
    final bytes = Uint8List(request.contentLength);
    var at = 0;
    await for (final part in request) {
      bytes.setAll(at, part);
      at += part.length;
    }
    final lines = await smart.looker.read(Pixels(width, height, bytes));
    if (lines == null) {
      return DrimeServer._fail(request, HttpStatus.internalServerError, 'The picture could not be read.');
    }
    return DrimeServer._reply(request, {
      'lines': [
        for (final line in lines) {'text': line.text, 'corners': line.corners},
      ],
    });
  }

  // Calls

  /// How far the pictures are looked at, and what somebody changes about it
  Future<void> _looking(HttpRequest request) async {
    final smart = _smart;
    final body = await DrimeServer._body(request);
    switch (body['action']) {
      case 'choose':
        smart?.choose(isOn: body['isOn'] as bool?, isOnlyCharging: body['isOnlyCharging'] as bool?);
      case 'retry':
        smart?.retryFailed();
      case 'regroup':
        await smart?.sortPeople(isAnew: true);
        _tellChange();
    }
    final progress = smart?.progress;
    return DrimeServer._reply(request, {
      'isPossible': smart != null,
      'isOn': smart?.isOn ?? false,
      'isOnlyCharging': smart?.store.isOnlyCharging ?? false,
      'all': progress?.all ?? 0,
      'done': progress?.done ?? 0,
      'failed': progress?.failed ?? 0,
      'isWorking': progress?.isWorking ?? false,
      'wait': progress?.wait?.name,
      'perPicture': progress?.perPicture?.inMilliseconds,
      'people': smart?.store.people().where((person) => !person.isHidden).length ?? 0,
    });
  }

  /// People: whether they may be looked for, whether they are kept in Drime, and what is there
  Future<void> _peopleCopy(HttpRequest request) async {
    final smart = _smart;
    final copy = smart?.copy;
    final body = await DrimeServer._body(request);
    switch (body['action']) {
      case 'allow':
        await smart?.allowPeople(true, isKept: body['isKept'] == true);
      case 'refuse':
        await smart?.allowPeople(false);
      case 'forget':
        await smart?.erasePeople();
        // names in what assistants can take back, and the portraits
        await _agentSide.forget();
        if (_portraits.existsSync()) {
          await _portraits.delete(recursive: true);
        }
        _tellChange();
        _agents?.libraryChanged();
      case 'keep':
        await copy?.keepPeople(true);
        unawaited(_smart?.run());
      case 'stop':
        await copy?.keepPeople(false);
      case 'erase':
        await copy?.keepPeople(false);
        await copy?.erasePeople();
    }
    final now = copy?.people;
    await DrimeServer._reply(request, {
      // null: nobody has answered yet
      'isAllowed': smart?.store.mayFindPeople,
      'canFind': smart != null,
      'isAnyoneKnown': smart?.store.hasPeople ?? false,
      'isPossible': copy != null,
      'isKept': now?.kept ?? false,
      'isErasing': now?.erasing ?? false,
      'isThere': now?.there ?? false,
      'isOlderThere': now?.older ?? false,
    });
  }

  KnownPerson _person(SmartIndex smart, String id) =>
      smart.store.people().where((person) => person.id == id).firstOrNull ??
      (throw const DrimeException(404, 'This person is no longer there.'));

  /// false: it is none of these
  Future<bool> _peopleCall(HttpRequest request, List<String> path) async {
    final smart = _smart;
    if (smart == null || path.skip(1).any((id) => id.contains('-') && !_personId.hasMatch(id))) {
      return false;
    }
    final store = smart.store;
    Future<void> merge(List<String> ids) async {
      if (ids.isEmpty) {
        throw const DrimeException(400, 'There is nobody to merge.');
      }
      _person(smart, ids.first);
      store.merge(ids.first, ids.skip(1), DateTime.now());
      _tellChange();
      await DrimeServer._reply(request, [
        for (final id in ids.skip(1)) {'id': id, 'success': true},
      ]);
    }

    List<String> ids(Map<String, dynamic> body, [String key = 'ids']) =>
        (body[key] as List? ?? const []).whereType<String>().toList();
    switch ((request.method, path)) {
      case ('GET', ['people']):
        final people = store.people();
        await DrimeServer._reply(request, {
          'people': [for (final person in people) _personAnswer(person)],
          'total': people.length,
          'hidden': people.where((person) => person.isHidden).length,
          'hasNextPage': false,
        });
      case ('POST', ['people', 'merge']):
        await merge(ids(await DrimeServer._body(request)));
      case ('POST', ['people', final id, 'merge']):
        await merge([id, ...ids(await DrimeServer._body(request))]);
      case ('POST', ['drime', 'people', final id, 'remove']):
        _person(smart, id);
        final entries = ids(await DrimeServer._body(request), 'assetIds').map(_photoOf).nonNulls;
        store.remove(id, entries, DateTime.now());
        _tellChange();
        await DrimeServer._reply(request, const <String, Object?>{});
      case ('GET', ['people', final id]):
        await DrimeServer._reply(request, _personAnswer(_person(smart, id)));
      case ('PUT' || 'PATCH', ['people', final id]):
        _person(smart, id);
        final body = await DrimeServer._body(request);
        store.change(
          id,
          DateTime.now(),
          name: (body['name'] as String?)?.trim(),
          birthDate: DateTime.tryParse('${body['birthDate'] ?? ''}'),
          isHidden: body['isHidden'] as bool?,
          isFavorite: body['isFavorite'] as bool?,
          cover: _photoOf('${body['featureFaceAssetId'] ?? ''}'),
        );
        _tellChange();
        await DrimeServer._reply(request, _personAnswer(_person(smart, id)));
      case ('GET', ['people', final id, 'thumbnail']):
        await _portrait(request, smart.faceOf(id), smart);
      case ('GET', ['drime', 'people', 'faces', final id]):
        final face = store.faces(withVectors: false).where((face) => '${face.id}' == id).firstOrNull;
        await _portrait(request, face, smart);
      case ('POST', ['drime', 'people', final id, 'review']):
        _person(smart, id);
        await DrimeServer._reply(request, {
          'matches': [
            for (final match in await smart.review(id))
              {'face': match.face, 'person': match.person, 'photos': match.photos},
          ],
        });
      case ('POST', ['drime', 'people', final id, 'alike']):
        _person(smart, id);
        await DrimeServer._reply(request, {'people': await smart.alike(id)});
      case ('POST', ['drime', 'people', final id, 'answer']):
        _person(smart, id);
        final body = await DrimeServer._body(request);
        final faces = (body['faces'] as List? ?? const []).whereType<int>().toList();
        if (body['isThem'] == true) {
          if (faces.isNotEmpty) {
            store.assign(faces, id, DateTime.now());
          }
          if (ids(body, 'people') case final others when others.isNotEmpty) {
            store.merge(id, others, DateTime.now());
          }
          _tellChange();
        } else {
          store.refuse(id, people: ids(body, 'people'), faces: faces);
        }
        await DrimeServer._reply(request, const <String, Object?>{});
      case ('POST', ['drime', 'people', 'groups']):
        final body = await DrimeServer._body(request);
        if (body['people'] is List) {
          store.changeGroup(
            ids(body, 'people'),
            DateTime.now(),
            name: body['name'] as String?,
            isRemoved: body['isRemoved'] == true,
          );
        }
        await DrimeServer._reply(request, {
          'groups': [
            for (final group in smart.groups()) {'id': group.id, 'people': group.people, 'name': group.name},
          ],
        });
      default:
        return false;
    }
    return true;
  }

  Future<void> _portrait(HttpRequest request, KnownFace? face, SmartIndex smart) async {
    final item = face == null ? null : smart.itemOf(face.photo);
    if (face == null || item == null || !_isOpen(item)) {
      throw const DrimeException(404, 'There is no picture of this person.');
    }
    final file = File('${_portraits.path}/${face.id}-${(face.x * 10000).round()}.jpg');
    if (!file.existsSync()) {
      final picture = await smart.portrait(face);
      if (picture == null) {
        throw const DrimeException(404, 'There is no picture of this person.');
      }
      await _portraits.create(recursive: true);
      final partial = File('${file.path}.${DrimeOAuth.random(6)}.new');
      await partial.writeAsBytes(picture);
      await partial.rename(file.path);
    }
    request.response.headers
      ..set(HttpHeaders.contentTypeHeader, 'image/jpeg')
      ..set(HttpHeaders.cacheControlHeader, 'private, max-age=86400')
      ..contentLength = await file.length();
    await request.response.addStream(file.openRead());
    await request.response.close();
  }

  // Search

  /// How well a photo fits a sentence, for those that do: from 2 the ones with all of it in the text on them, from 1
  /// those that say it somewhere (also in the caption or the names of file, album, place and people), below 1 those that
  /// look like it.
  Future<Map<int, double>> _fitting(String sentence) async {
    final words = SearchPlan.words(sentence);
    if (words.isEmpty) {
      return const {};
    }
    final smart = _smart;
    final scores = <int, double>{};
    // one or two letters say nothing about a picture
    if (smart != null && words.join().length >= 3) {
      if (await smart.looker.sentence('a photo of ${sentence.trim()}') case final wanted?) {
        scores.addAll(smart.store.like(wanted));
      }
    }
    final names = <int, List<String>>{};
    for (final album in _notes.sets(DrimeNotes.albums)) {
      for (final entry in library.membersOf(album)) {
        (names[entry] ??= []).add('${album['name'] ?? ''}');
      }
    }
    if (smart != null) {
      for (final person in smart.store.people().where((person) => person.name.isNotEmpty && !person.isHidden)) {
        for (final face in smart.store.faces(person: person.id, withVectors: false)) {
          (names[face.photo] ??= []).add(person.name);
        }
      }
    }
    final texts = smart?.store.texts ?? const {};
    for (final item in _everywhere) {
      final entry = item.entry.id;
      final place = _place(item);
      final where = place == null ? null : places?.find(place.latitude, place.longitude);
      final name = SmartStore.fold(item.entry.name);
      final said = _parted(
        [?_notes.photo(item.entry, 'description'), ?where?.city, ?where?.country, ...?names[entry]].join('\n'),
      );
      final text = texts[entry] ?? '';
      if (words.every(text.contains)) {
        scores[entry] = 2 + (scores[entry] ?? 0);
      } else if (words.every((word) => said.contains(' $word') || name.contains(word) || text.contains(word))) {
        scores[entry] = 1 + (scores[entry] ?? 0);
      }
    }
    return scores;
  }

  /// A space before every word
  static String _parted(String text) =>
      ' ${SmartStore.fold(text).replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')}';

  Set<int> _photosOf(List<String> people) => people
      .map(
        (id) => {for (final face in _smart?.store.faces(person: id, withVectors: false) ?? const []) face.photo as int},
      )
      .reduce((all, some) => all.intersection(some));
}
