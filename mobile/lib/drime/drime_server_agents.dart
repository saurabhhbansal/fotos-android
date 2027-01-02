part of 'drime_server.dart';

/// The library as AI assistants see and change it (`AgentAdapter.swift`). Hidden and deleted photos and those of shared
/// albums do not exist here. Photos that are only on this phone can be looked at, and changed only once Drime has them.
class _AgentSide implements AgentHost {
  /// Assistants get people from this many photos on, and those with a name. Other faces count as unknown.
  static const _personFrom = 3;

  /// The kinds of the pages "Media Types" and "Utilities", as assistants name them (`AgentCatalog.kinds` on the iPhone)
  static const _kindNames = <PhotoKind, String>{
    .screenshots: 'screenshot',
    .screenRecordings: 'screen recording',
    .proRes: 'prores',
    .imports: 'import',
    .selfies: 'selfie',
    .portrait: 'portrait',
    .panoramas: 'panorama',
    .livePhotos: 'live photo',
    .timeLapse: 'time-lapse',
    .sloMo: 'slo-mo',
    .cinematic: 'cinematic',
    .bursts: 'burst',
    .spatial: 'spatial',
    .longExposure: 'long exposure',
    .animated: 'animated',
    .raw: 'raw',
    .receipts: 'receipt',
    .documents: 'document',
    .handwriting: 'handwriting',
    .illustrations: 'illustration',
    .qrCodes: 'qr code',
    .pets: 'pet',
  };

  /// Kinds without a page, which only the words for a picture tell
  static const _kindWords = {'food', 'map', 'whiteboard'};
  static const _person = 'person-';
  static const _album = 'album-';

  final DrimeServer server;
  final _labels = AgentLabels();
  (String, Map<String, PeopleReview>)? _reviews;

  _AgentSide(this.server);

  DrimeNotes get _notes => server.library.notes;
  Directory get _undone => Directory('${server.directory.path}/agent-people');

  /// "p12" is a file in Drime. A photo that is only on this phone is named by its content: "l" and its SHA-256, which
  /// goes on naming it once it is backed up.
  static String _driveId(int entry) => 'p$entry';
  static String _phoneId(String hash) => 'l$hash';
  static final _phoneName = RegExp(r'^l[0-9a-f]{64}$');

  String idOf(int entry) => switch (server._smart?.photoOf(entry)) {
    final photo? => _phoneId(DrimeItem.toHex(photo.checksum)),
    null => _driveId(entry),
  };

  /// The number of a photo, also of one that is only on this phone
  int? _entry(String id) {
    if (!_phoneName.hasMatch(id)) {
      return id.startsWith('p') ? int.tryParse(id.substring(1)) : null;
    }
    return _item(id)?.entry.id ?? server._smart?.phoneEntry(SmartIndex.phoneId(DrimeItem.toBase64(id.substring(1))));
  }

  /// A photo that is in Drime, which alone can be changed
  DrimeItem? _item(String id) {
    final DrimeItem? item;
    if (_phoneName.hasMatch(id)) {
      // backed up since the assistant saw it
      item = server.library.withContent(id.substring(1));
    } else {
      final entry = _entry(id);
      item = entry == null ? null : server.library.item(entry);
    }
    return item != null && server._isOpen(item) ? item : null;
  }

  List<DrimeItem> _there(Iterable<String> ids) => ids.map(_item).nonNulls.toList();

  Iterable<DrimeItem> get _open => server.library.items.where(server._isOpen);

  /// Not backed up yet. (Known only once the app knows what is in Drime: a hidden photo never looks like one of these.)
  Iterable<DrimeItem> get _onlyHere => server._smart?.phoneItems ?? const [];

  @override
  Set<String> get visible => {
    for (final item in _open) ...[
      _driveId(item.entry.id),
      // the name it had while it was only on this phone still stands for it
      if (item.entry.fileHash case final hash?) _phoneId(hash),
    ],
    for (final item in _onlyHere) idOf(item.entry.id),
  };

  @override
  Future<DrimeEntry> folder() => server.shared.appFolder(AgentCenter.folderName);

  @override
  ({String id, String name}) get phone => (id: server.library.devices.id, name: server.library.devices.name);

  // Photos

  @override
  String? current(String item) => switch (_item(item)) {
    final item? => _driveId(item.entry.id),
    null => null,
  };

  @override
  bool isOnlyOnPhone(String item) => _item(item) == null && (_entry(item) ?? 0) < 0;

  @override
  bool isFavorite(String item) => switch (_item(item)) {
    final item? => server._isFavorite(item),
    null => false,
  };

  @override
  String caption(String item) => switch (_item(item)) {
    final item? => '${_notes.photo(item.entry, 'description') ?? ''}',
    null => '',
  };

  Future<void> _edit(void Function(DateTime now) change) async {
    await server.library.edit(change);
    server._tellChange();
  }

  @override
  Future<void> setFavorite(List<String> items, bool value) => _edit((now) {
    for (final item in _there(items)) {
      _notes.setPhoto(item.entry, 'favorite', value, now);
    }
  });

  @override
  Future<void> setCaptions(Map<String, String> captions) => _edit((now) {
    captions.forEach((id, text) {
      if (_item(id) case final item?) {
        _notes.setPhoto(item.entry, 'description', text, now);
      }
    });
  });

  // Albums

  DrimeSet? _set(String album) =>
      album.startsWith(_album) ? _notes.set(DrimeNotes.albums, album.substring(_album.length)) : null;

  DrimeSet _require(String album) => _set(album) ?? (throw const DrimeException(404, 'The album no longer exists.'));

  @override
  String? albumName(String album) => switch (_set(album)) {
    final set? => '${set['name'] ?? ''}',
    null => null,
  };

  @override
  Set<String> albumMembers(String album) => switch (_set(album)) {
    final set? => {for (final item in server._in(set)) _driveId(item.entry.id)},
    null => const {},
  };

  @override
  Future<String> createAlbum(String name, List<String> items, {required String request}) async {
    final id = AgentText.madeAlbum(request);
    await _edit((now) {
      // made before the app ended and could note it: the person may have changed it since
      if (_notes.has(DrimeNotes.albums, id)) {
        return;
      }
      _notes.create(DrimeNotes.albums, now, id: id);
      _notes.setField(DrimeNotes.albums, id, 'name', name, now);
      for (final item in _there(items)) {
        server.library.setMember(DrimeNotes.albums, id, item.entry.id, true, now);
      }
    });
    return '$_album$id';
  }

  @override
  Future<void> renameAlbum(String album, String name) =>
      _edit((now) => _notes.setField(DrimeNotes.albums, _require(album).id, 'name', name, now));

  Future<void> _members(String album, List<String> items, bool isIn) => _edit((now) {
    final id = _require(album).id;
    for (final item in _there(items)) {
      server.library.setMember(DrimeNotes.albums, id, item.entry.id, isIn, now);
    }
  });

  @override
  Future<void> addToAlbum(String album, List<String> items) => _members(album, items, true);

  @override
  Future<void> removeFromAlbum(String album, List<String> items) => _members(album, items, false);

  @override
  Future<void> deleteAlbum(String album) =>
      _edit((now) => _notes.setField(DrimeNotes.albums, _require(album).id, 'deleted', true, now));

  // People

  SmartStore get _store =>
      server._smart?.store ?? (throw const DrimeException(409, 'This phone does not recognise people.'));

  static String _real(String person) => person.startsWith(_person) ? person.substring(_person.length) : person;

  List<int> _entries(Iterable<String> items) => items.map(_entry).nonNulls.toList();

  @override
  String? personName(String person) =>
      server._smart?.store.people().where((known) => known.id == _real(person) && !known.isHidden).firstOrNull?.name;

  @override
  Future<void> setPersonName(String person, String name) async {
    _store.change(_real(person), DateTime.now(), name: name);
    server._tellChange();
  }

  /// Who is on how many photos that can be seen, and who of them an assistant knows
  ({Map<String, Set<int>> photos, List<KnownPerson> listed, Set<String> hidden}) _who(
    SmartStore store,
    List<KnownFace> faces,
  ) {
    final photos = <String, Set<int>>{};
    for (final face in faces) {
      if (face.person case final person?) {
        (photos[person] ??= {}).add(face.photo);
      }
    }
    final people = store.people();
    return (
      photos: photos,
      listed: [
        for (final person in people)
          if (photos[person.id]?.length case final count? when !person.isHidden)
            if (count >= _personFrom || person.name.isNotEmpty) person,
      ],
      hidden: {
        for (final person in people)
          if (person.isHidden) person.id,
      },
    );
  }

  List<KnownFace> _openFaces(SmartStore store, {bool withVectors = true}) {
    final open = {for (final item in _open.followedBy(_onlyHere)) item.entry.id};
    return store.faces(withVectors: withVectors).where((face) => open.contains(face.photo)).toList();
  }

  /// Does [change] and keeps what takes it back.
  Future<String?> _remembered(void Function() change) async {
    final undo = _store.remembered(change);
    if (undo == null) {
      return null;
    }
    server._tellChange();
    await _undone.create(recursive: true);
    final id = SmartStore.newId();
    await File('${_undone.path}/$id.json').writeAsString(jsonEncode(undo), flush: true);
    final files = _undone.listSync().whereType<File>().toList();
    if (files.length > 1000) {
      final times = {for (final file in files) file: file.lastModifiedSync()};
      files.sort((a, b) => times[a]!.compareTo(times[b]!));
      for (final file in files.take(files.length - 1000)) {
        await file.delete();
      }
    }
    return id;
  }

  @override
  Future<AgentPeopleResult> addToPerson(String person, List<String> items, {String? from, String? create}) async {
    final store = _store;
    final faces = _openFaces(store);
    final who = _who(store, faces);
    final id = _real(person);
    final (:chosen, :already, :refused) = PeopleEdits.choose(
      faces,
      _entries(items),
      id,
      listed: {for (final person in who.listed) person.id},
      hidden: who.hidden,
      from: from == null ? null : _real(from),
    );
    final undo = chosen.isEmpty
        ? null
        : await _remembered(() => store.assign(chosen, id, DateTime.now(), create: create));
    return (applied: chosen.length, already: already, refused: refused, undo: undo);
  }

  @override
  Future<AgentPeopleResult> removeFromPerson(String person, List<String> items) async {
    final store = _store;
    final id = _real(person);
    final on = {for (final face in store.faces(person: id, withVectors: false)) face.photo};
    final entries = _entries(items);
    final todo = entries.where(on.contains).toList();
    final undo = todo.isEmpty ? null : await _remembered(() => store.remove(id, todo, DateTime.now()));
    return (applied: todo.length, already: entries.length - todo.length, refused: const <String, int>{}, undo: undo);
  }

  @override
  Future<AgentPeopleResult> mergePeople(List<String> others, String into) async {
    final store = _store;
    final undo = await _remembered(() => store.merge(_real(into), others.map(_real), DateTime.now()));
    return (applied: undo == null ? 0 : others.length, already: 0, refused: const <String, int>{}, undo: undo);
  }

  @override
  Future<AgentPeopleResult> hidePerson(String person) async {
    final store = _store;
    final undo = await _remembered(() => store.change(_real(person), DateTime.now(), isHidden: true));
    return (applied: undo == null ? 0 : 1, already: 0, refused: const <String, int>{}, undo: undo);
  }

  @override
  Future<int> restorePeople(String undo) async {
    final file = File('${_undone.path}/$undo.json');
    if (!_Smart._personId.hasMatch(undo) || !file.existsSync()) {
      return 0;
    }
    final count = _store.takeBack(jsonDecode(await file.readAsString()) as Map<String, dynamic>, DateTime.now());
    await file.delete();
    server._tellChange();
    return count;
  }

  Future<void> forget() async {
    if (_undone.existsSync()) {
      await _undone.delete(recursive: true);
    }
  }

  // The list

  Duration _offset(DrimeItem item) {
    final taken = server._taken(item);
    return server
        ._clock(item)
        .difference(DateTime.fromMillisecondsSinceEpoch(taken.millisecondsSinceEpoch, isUtc: true));
  }

  static AgentStored _stored(DrimeEntry entry) =>
      (hash: entry.hash, name: entry.name, bytes: entry.size, mime: entry.mime ?? DrimeMedia.mime(entry.name));

  @override
  Future<AgentCatalog?> catalog(AgentSharing sharing, Map<String, String> chosen) async {
    server._smart?.settle();
    final items = _open.followedBy(_onlyHere).toList();
    if (items.isEmpty) {
      return null;
    }
    final smart = server._smart;
    final store = smart?.store;
    var labels = const <int, List<String>>{};
    if (smart != null) {
      try {
        labels = await _labels.of(items.map((item) => item.entry.id), smart.store, smart.looker);
      } on Exception {
        // a list without these words is better than none
        labels = const {};
      }
    }
    final lines = store?.lines() ?? const {};
    final kinds = <int, List<String>>{};
    (await server._sort(items, where: server._isOpen)).forEach((kind, entries) {
      if (_kindNames[kind] case final name?) {
        for (final entry in entries) {
          (kinds[entry] ??= []).add(name);
        }
      }
    });
    final here = smart?.phone.localIds() ?? const {};
    final names = {for (final MapEntry(:key, :value) in chosen.entries) value: key};
    String personId(String id) => names['$_person$id'] ?? '$_person$id';

    AgentRow row(DrimeItem item) {
      final entry = item.entry;
      final phone = smart?.photoOf(entry.id);
      final read = server.details.of(entry);
      final size = server._sizeOf(entry) ?? (width: phone?.width ?? 0, height: phone?.height ?? 0);
      final place = server._place(item);
      final motion = item.motionId == null ? null : server.library.entry(item.motionId!);
      final seen = labels[entry.id] ?? const <String>[];
      final edit = server._editOf(entry);
      final recipe = edit?.recipe;
      // (the file in Drime is that of an earlier edit until the new one arrived)
      final edited = edit != null && server._editedNote(entry)?.key == edit.key
          ? server.library.editedFile(entry.id)
          : null;
      return AgentRow(
        id: idOf(entry.id),
        version: recipe == null
            ? '1'
            : 'e${sha256.convert(utf8.encode(jsonEncode(recipe.toJson()))).toString().substring(0, 12)}',
        isVideo: item.isVideo,
        taken: server._taken(item),
        offset: _offset(item),
        name: entry.name,
        size: entry.size,
        width: size.width,
        height: size.height,
        duration: read?.duration ?? phone?.length,
        isLive: motion != null || (phone?.isLive ?? false),
        isFavorite: server._isFavorite(item),
        isOnPhone: phone != null || here.containsKey(item.checksum),
        content: entry.fileHash == null ? null : server._content(item),
        caption: caption(idOf(entry.id)),
        latitude: place?.latitude,
        longitude: place?.longitude,
        kinds: [...?kinds[entry.id], ...seen.where(_kindWords.contains)],
        labels: seen.where((word) => !_kindWords.contains(word)).toList(),
        text: [for (final line in lines[entry.id] ?? const <SeenLine>[]) line.text].join('\n'),
        original: phone == null ? _stored(entry) : null,
        motion: motion == null ? null : _stored(motion),
        edited: edited == null ? null : _stored(edited),
        isStale: edit != null && edited == null,
      );
    }

    var people = const <AgentGroup>[];
    var fits = const <String, AgentFit>{};
    final unknown = <String, int>{};
    if (sharing.people && store != null) {
      final faces = _openFaces(store);
      final who = _who(store, faces);
      final listed = {for (final person in who.listed) person.id};
      people = [
        for (final person in who.listed)
          (id: personId(person.id), name: person.name, items: who.photos[person.id]!.map(idOf).toSet()),
      ];
      for (final face in faces.where((face) => PeopleEdits.isUnknown(face, listed, who.hidden))) {
        unknown.update(idOf(face.photo), (count) => count + 1, ifAbsent: () => 1);
      }
      final years = {
        for (final item in items) item.entry.id: AgentText.time(server._taken(item), _offset(item)).substring(0, 4),
      };
      fits = {
        for (final MapEntry(:key, :value) in (await _review(faces, listed, who.hidden)).entries)
          personId(key): _fit(value, personId, years),
      };
    }

    // only neighbours are compared
    final vectors = <String, Float32List?>{};
    Float32List? vector(String id) {
      if (vectors.length > 200) {
        vectors.clear();
      }
      return vectors[id] ??= store?.vector(_entry(id)!);
    }

    ({int used, int total})? usage;
    try {
      usage = await server.api.usage();
    } on DrimeException {
      usage = null;
    }
    return AgentCatalog(
      sharing: sharing,
      rows: items.map(row),
      albums: [
        for (final album in _notes.sets(DrimeNotes.albums))
          (id: '$_album${album.id}', name: '${album['name'] ?? ''}', items: albumMembers('$_album${album.id}')),
      ],
      people: people,
      fits: fits,
      unknown: unknown,
      likeness: (a, b) => switch ((vector(a), vector(b))) {
        (final x?, final y?) => dot(x, y),
        _ => null,
      },
      usage: usage,
    );
  }

  /// Comparing all faces takes a while: only done again when faces, people or the photos are other ones.
  Future<Map<String, PeopleReview>> _review(List<KnownFace> faces, Set<String> listed, Set<String> hidden) async {
    final key = DrimeServer._fingerprint([
      listed.toList()..sort(),
      hidden.toList()..sort(),
      for (final face in faces) [face.id, face.photo, face.person, face.isManual, face.notPeople.length],
    ]);
    if (_reviews case (final known, final reviews) when known == key) {
      return reviews;
    }
    final reviews = await _reviewApart(faces, listed, hidden);
    _reviews = (key, reviews);
    return reviews;
  }

  /// On its own, because an isolate gets everything around it as well
  static Future<Map<String, PeopleReview>> _reviewApart(
    List<KnownFace> faces,
    Set<String> people,
    Set<String> hidden,
  ) => Isolate.run(() => PeopleFit.review(faces, people, hidden));

  AgentFit _fit(PeopleReview review, String Function(String) personId, Map<int, String> years) {
    int whole(double fit) => (fit * 100).round();
    List<Object?> rows(List<PeopleRow> rows) => [
      for (final row in rows)
        {
          'id': idOf(row.photo),
          'y': years[row.photo],
          if (row.look case final look?) 'l': look + 1,
          if (row.fit case final fit?) 'f': whole(fit),
          if (row.near case final near?) 'n': personId(near),
          if (row.nearFit case final fit?) 'nf': whole(fit),
          if (row.isConfirmed) 'c': true,
        },
    ];
    return {
      'same': whole(PeopleFit.link),
      'apart': whole(PeopleFit.suggest),
      'looks': [
        for (final look in review.looks)
          {
            'photos': look.photos,
            'fit': whole(look.fit),
            if (look.near case final near?) 'near': personId(near),
            if (look.nearFit case final fit?) 'near_fit': whole(fit),
            'examples': look.examples.map(idOf).toList(),
          },
      ],
      'inside': rows(review.inside),
      'missing': rows(review.missing),
      'alike': [
        for (final (:person, :fit) in review.alike) {'id': personId(person), 'fit': whole(fit)},
      ],
    };
  }

  /// Drawn anew by the phone, so nothing about where and when is in it
  @override
  Future<Uint8List?> picture(String item) async {
    final smart = server._smart;
    // (also of a photo that is only on this phone)
    final there = _item(item) ?? smart?.itemOf(_entry(item) ?? 0);
    if (smart == null || there == null) {
      return null;
    }
    try {
      final edit = server._editOf(there.entry);
      final edited = edit == null ? null : await server._finished(there.entry, edit);
      if (edit != null && edited == null) {
        return null;
      }
      final SmartSource? source = edited == null
          ? await smart.sourceOf(there, smart.phone.localIds()[there.checksum])
          : (localId: null, isVideo: false, path: edited.path, bytes: null, video: null);
      return source == null ? null : await smart.phone.jpeg(source, 512);
    } on DrimeException catch (error) {
      if (error.status == 0 || error.status == 401 || error.status >= 429) {
        rethrow;
      }
      return null;
    }
  }
}
