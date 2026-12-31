part of 'drime_server.dart';

/// Memories and trips (see [MemoryRules] and [TripRules]), and what the person changed about them. That stays on this
/// phone: who or what somebody doesn't want to be reminded of is nobody else's business.
extension _Memories on DrimeServer {
  static const _never = {
    PhotoKind.screenshots,
    PhotoKind.screenRecordings,
    PhotoKind.receipts,
    PhotoKind.documents,
    PhotoKind.qrCodes,
  };

  File get _memoryFile => File('${directory.path}/memories.json');

  /// Lists and maps by the names of [MemoryChoices], `quiet`: people who don't come up. A photo is named as the app names
  /// it, so one that was only on this phone has another name once it is in Drime; [_named] finds it by both.
  Future<Map<String, dynamic>> _memoryChoices() async {
    if (_changedMemories case final known?) {
      return known;
    }
    Map<String, dynamic> read;
    try {
      read = jsonDecode(await _memoryFile.readAsString()) as Map<String, dynamic>;
    } on FileSystemException {
      read = {};
    } on FormatException {
      read = {};
    }
    return _changedMemories ??= read;
  }

  Future<void> _writeMemories() async {
    final partial = File('${_memoryFile.path}.new');
    await partial.writeAsString(jsonEncode(_changedMemories), flush: true);
    await partial.rename(_memoryFile.path);
  }

  Future<void> _forgetMemories() async {
    _changedMemories = {};
    if (_memoryFile.existsSync()) {
      await _memoryFile.delete();
    }
  }

  static Set<String> _strings(Object? list) => {...(list as List? ?? const []).whereType<String>()};

  /// What the app calls every photo, also by the name it had before it was in Drime
  Map<String, int> _named() {
    final names = <String, int>{};
    for (final item in _everywhere) {
      names[SmartIndex.phoneId(item.checksum)] = item.entry.id;
      names[_Smart._assetId(item)] = item.entry.id;
      for (final copy in item.copies) {
        names[DrimeServer.assetId(copy.entry.id)] = item.entry.id;
      }
    }
    return names;
  }

  /// People the person doesn't want to be reminded of, and those who are hidden
  Future<Set<String>> _quietPeople() async {
    final store = _smart?.store;
    if (store == null) {
      return const {};
    }
    return {
      for (final person in _strings((await _memoryChoices())['quiet'])) ?store.here(person),
      for (final person in store.people())
        if (person.isHidden) person.id,
    };
  }

  /// Photos the app never shows by itself: those that look like something nobody wants to be shown, and those of people
  /// who don't come up
  Future<Set<int>> _unasked() async {
    final smart = _smart;
    final out = _leftOut();
    if (smart != null) {
      for (final sight in _Featured._unwanted) {
        if (await _sentence('a photo of $sight') case final wanted?) {
          out.addAll(smart.store.like(wanted).keys);
        }
      }
      for (final person in await _quietPeople()) {
        out.addAll(smart.store.faces(person: person, withVectors: false).map((face) => face.photo));
      }
    }
    return out;
  }

  /// A sentence always means the same, and there are only a few that are asked for again and again.
  Future<Float32List?> _sentence(String text) async =>
      _sentences[text] ??
      switch (await _smart?.looker.sentence(text)) {
        final meaning? => _sentences[text] = meaning,
        null => null,
      };

  bool _isShown(DrimeItem item) => _isOpen(item) && _visibility(item) == _timeline;

  MemoryPhoto _memoryPhoto(DrimeItem item) {
    final (read, here) = (details.of(item.entry), _smart?.photoOf(item.entry.id));
    final (width, height) = (read?.width ?? here?.width, read?.height ?? here?.height);
    final place = _place(item);
    final name = place == null ? null : places?.find(place.latitude, place.longitude);
    return (
      id: item.entry.id,
      clock: _clock(item),
      isVideo: item.isVideo,
      isFavorite: _isFavorite(item),
      isLive: item.motionId != null || (here?.isLive ?? false),
      length: read?.duration ?? here?.length,
      ratio: width == null || height == null || width == 0 || height == 0 ? null : width / height,
      lat: place?.latitude,
      lon: place?.longitude,
      city: name?.city,
      country: name?.country,
    );
  }

  /// Without anything: the memories there are now. Else one change (see `MemoryService` in the app).
  Future<void> _memoriesCall(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    if (body.isNotEmpty) {
      await _changeMemories(body);
      return DrimeServer._reply(request, const <String, Object?>{});
    }
    final (memories, items) = await _allMemories();
    final favorites = _strings((await _memoryChoices())['favorites']);
    String name(int entry) => _Smart._assetId(items[entry]!);
    return DrimeServer._reply(request, {
      'memories': [
        for (final memory in memories)
          {
            'id': memory.id,
            'kind': memory.kind.name,
            'year': ?memory.year,
            'name': ?memory.name,
            'person': ?memory.person,
            'title': ?memory.title,
            'date': memory.date.toIso8601String(),
            'isFavorite': favorites.contains(memory.id),
            'cover': name(memory.cover),
            'ids': [for (final photo in memory.photos) name(photo)],
          },
      ],
    });
  }

  /// What was taken a moment ago counts as well.
  void _settlePhone() {
    if (_smart?.settle() ?? false) {
      _tellChange();
    }
  }

  Future<(List<MemorySet>, Map<int, DrimeItem>)> _allMemories() async {
    _settlePhone();
    final said = await _memoryChoices();
    final items = {
      for (final item in _everywhere)
        if (_isShown(item)) item.entry.id: item,
    };
    final kinds = await _sort(items.values);
    final smart = _smart;
    final texts = smart?.store.texts ?? const <int, String>{};
    final unasked = await _unasked();
    final papers = {for (final kind in _never) ...?kinds[kind]};
    final quiet = await _quietPeople();
    final ofQuiet = {
      for (final person in quiet) ...?smart?.store.faces(person: person, withVectors: false).map((face) => face.photo),
    };
    final names = _named();
    Set<int> found(Object? list) => {for (final id in _strings(list)) ?names[id]};
    Map<String, T> each<T>(String key, T? Function(Object? value) read) => {
      for (final MapEntry(key: id, :value) in (said[key] as Map? ?? const {}).entries) '$id': ?read(value),
    };
    final MemoryChoices choices = (
      favorites: _strings(said['favorites']),
      deleted: _strings(said['deleted']),
      titles: each('titles', (value) => value as String?),
      lessDays: _strings(said['lessDays']),
      lessPlaces: _strings(said['lessPlaces']),
      lessPeople: {
        for (final person in _strings(said['lessPeople'])) ...[person, ?smart?.store.here(person)],
      },
      removed: each('removed', found),
      covers: each('covers', (value) => names[value]),
      added: each('added', (value) => found(value).toList()),
      own: [
        for (final memory in (said['own'] as List? ?? const []).whereType<Map<String, dynamic>>())
          (
            id: '${memory['id']}',
            title: '${memory['title']}',
            photos: found(memory['ids']).toList(),
            created: DateTime.tryParse('${memory['created']}') ?? DateTime.utc(1970),
          ),
      ],
    );
    final own = <MemoryPhoto>[];
    final picked = <MemoryPhoto>[];
    for (final MapEntry(key: entry, value: item) in items.entries) {
      if (ofQuiet.contains(entry)) {
        continue;
      }
      final photo = _memoryPhoto(item);
      own.add(photo);
      if (!unasked.contains(entry) && !papers.contains(entry) && !FeaturedRules.isTextHeavy(texts[entry] ?? '')) {
        picked.add(photo);
      }
    }
    final people = <BirthdayPerson>[
      if (smart != null)
        for (final person in smart.store.people())
          if (person.birthDate case final birthDate? when person.name.isNotEmpty && !quiet.contains(person.id))
            (
              id: person.id,
              name: person.name,
              birthDate: birthDate,
              photos: {for (final face in smart.store.faces(person: person.id, withVectors: false)) face.photo},
            ),
    ];
    final here = DateTime.now();
    final now = DateTime.utc(here.year, here.month, here.day, here.hour, here.minute);
    return (await _buildMemories(picked, own, people, choices, now), items);
  }

  // (on its own, so that nothing but these goes to the other isolate)
  static Future<List<MemorySet>> _buildMemories(
    List<MemoryPhoto> photos,
    List<MemoryPhoto> own,
    List<BirthdayPerson> people,
    MemoryChoices choices,
    DateTime now,
  ) => Isolate.run(() => MemoryRules.build(photos, own: own, people: people, choices: choices, now: now));

  Future<void> _changeMemories(Map<String, dynamic> body) async {
    final said = await _memoryChoices();
    final id = '${body['id'] ?? ''}';
    void put(String list, Iterable<String> values, {bool isOn = true}) {
      final all = _strings(said[list]);
      isOn ? all.addAll(values) : all.removeAll(values);
      said[list] = all.toList();
    }

    void set(String map, Object? value) {
      final all = (said[map] as Map? ?? {}).cast<String, dynamic>();
      value == null ? all.remove(id) : all[id] = value;
      said[map] = all;
    }

    Set<String> photos(String map) => _strings((said[map] as Map? ?? const {})[id]);
    final ids = _strings(body['ids']);
    switch (body['action']) {
      case 'favorite':
        put('favorites', [id], isOn: body['on'] == true);
      case 'delete':
        final own = [...?(said['own'] as List?)];
        final before = own.length;
        own.removeWhere((memory) => (memory as Map)['id'] == id);
        said['own'] = own;
        // one the app made would be made again
        if (own.length == before) {
          put('deleted', [id]);
        }
        put('favorites', [id], isOn: false);
      case 'rename':
        final title = '${body['title'] ?? ''}'.trim();
        set('titles', title.isEmpty ? null : title);
      case 'less':
        put('lessDays', _strings(body['days']));
        put('lessPlaces', [?body['place'] as String?]);
        put('lessPeople', [?body['person'] as String?]);
      case 'remove':
        set('removed', {...photos('removed'), ...ids}.toList());
        set('added', photos('added').difference(ids).toList());
      case 'add':
        set('added', {...photos('added'), ...ids}.toList());
        set('removed', photos('removed').difference(ids).toList());
      case 'cover':
        set('covers', ids.firstOrNull);
      case 'make' when ids.length >= MemoryRules.least:
        said['own'] = [
          {
            'id': 'custom-${SmartStore.newId()}',
            'title': '${body['title'] ?? ''}'.trim(),
            'ids': ids.toList(),
            'created': DateTime.now().toUtc().toIso8601String(),
          },
          ...?(said['own'] as List?),
        ];
      default:
        throw const DrimeException(400, 'That is not known here.');
    }
    await _writeMemories();
  }

  /// Which people don't come up in anything the app picks by itself. With `person`: changes it for one.
  Future<void> _quiet(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final said = await _memoryChoices();
    final store = _smart?.store;
    // people who were put together since are one
    final quiet = {for (final person in _strings(said['quiet'])) store?.here(person) ?? person};
    if (body['person'] case final String person) {
      body['on'] == true ? quiet.add(person) : quiet.remove(person);
      said['quiet'] = quiet.toList();
      await _writeMemories();
    }
    return DrimeServer._reply(request, {'people': quiet.toList()});
  }

  Future<void> _trips(HttpRequest request) async {
    _settlePhone();
    final leftOut = _leftOut();
    final shots = <TripShot>[];
    final names = <String>[];
    for (final item in _everywhere) {
      if (_isShown(item) && !leftOut.contains(item.entry.id)) {
        final photo = _memoryPhoto(item);
        if ((photo.lat, photo.lon) case (final lat?, final lon?)) {
          shots.add((date: photo.clock, lat: lat, lon: lon, city: photo.city, country: photo.country));
          names.add(_Smart._assetId(item));
        }
      }
    }
    return DrimeServer._reply(request, {
      'trips': [
        for (final trip in await _findTrips(shots))
          {
            'title': trip.title,
            'ids': [for (final shot in trip.shots) names[shot]],
          },
      ],
    });
  }

  static Future<List<({List<int> shots, String? title})>> _findTrips(List<TripShot> shots) =>
      Isolate.run(() => TripRules.trips(shots));
}
