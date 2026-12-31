import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/analysis_parts.dart';
import 'package:immich_mobile/drime/smart/fold.dart';
import 'package:immich_mobile/drime/smart/people.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';
import 'package:sqlite3/sqlite3.dart';

/// What the models said about the pictures, and the people somebody named. A copy can be in Drime (`AnalysisCopy`).
///
/// Names and corrections are the person's: tables and columns are only ever added.
class SmartStore {
  /// Raised when pictures have to be looked at again. That takes a night.
  static const version = 1;

  final Database _db;
  final String path;

  /// Told when somebody changed something about people by hand
  void Function()? changedByHand;

  /// Of all pictures, ready to be compared with a sentence
  final Map<int, Int8List> _vectors = {};
  Map<int, String>? _texts;

  SmartStore(this.path) : _db = sqlite3.open(path) {
    _db.execute('''
      PRAGMA journal_mode = WAL;
      CREATE TABLE IF NOT EXISTS picture (
        entry INTEGER PRIMARY KEY, size INTEGER NOT NULL, version INTEGER NOT NULL, edge INTEGER NOT NULL,
        vector BLOB, text TEXT NOT NULL DEFAULT '', boxes TEXT NOT NULL DEFAULT '[]');
      CREATE TABLE IF NOT EXISTS face (
        id INTEGER PRIMARY KEY AUTOINCREMENT, entry INTEGER NOT NULL,
        x REAL NOT NULL, y REAL NOT NULL, width REAL NOT NULL, height REAL NOT NULL, quality REAL NOT NULL,
        vector BLOB, person TEXT, manual INTEGER NOT NULL DEFAULT 0, not_people TEXT NOT NULL DEFAULT '[]');
      CREATE INDEX IF NOT EXISTS face_entry ON face (entry);
      CREATE INDEX IF NOT EXISTS face_person ON face (person);
      CREATE TABLE IF NOT EXISTS person (
        id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', birth_date TEXT, hidden INTEGER NOT NULL DEFAULT 0,
        created INTEGER NOT NULL, changed INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS phone_photo (id INTEGER PRIMARY KEY AUTOINCREMENT, checksum TEXT NOT NULL UNIQUE);
      CREATE TABLE IF NOT EXISTS told_face (
        checksum TEXT NOT NULL, x REAL NOT NULL, y REAL NOT NULL, width REAL NOT NULL, height REAL NOT NULL,
        person TEXT, manual INTEGER NOT NULL DEFAULT 0, not_people TEXT NOT NULL DEFAULT '[]');
      CREATE INDEX IF NOT EXISTS told_face_checksum ON told_face (checksum);
      CREATE TABLE IF NOT EXISTS joined (id TEXT PRIMARY KEY, target TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS unnamed (id TEXT PRIMARY KEY);
      CREATE TABLE IF NOT EXISTS people_group (
        id TEXT PRIMARY KEY, people TEXT NOT NULL, name TEXT, removed INTEGER NOT NULL DEFAULT 0,
        created INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS choice (name TEXT PRIMARY KEY, value INTEGER NOT NULL);
    ''');
    _addColumn('picture', 'checksum', 'TEXT');
    _addColumn('picture', 'without_faces', 'INTEGER NOT NULL DEFAULT 0');
    _addColumn('picture', 'has_code', 'INTEGER');
    _addColumn('person', 'favorite', 'INTEGER NOT NULL DEFAULT 0');
    _addColumn('person', 'cover', 'INTEGER');
    _addColumn('person', 'not_people', "TEXT NOT NULL DEFAULT '[]'");
    for (final row in _db.select('SELECT entry, vector FROM picture WHERE vector IS NOT NULL')) {
      _vectors[row['entry'] as int] = Int8List.sublistView(row['vector'] as Uint8List);
    }
  }

  void _addColumn(String table, String name, String type) {
    if (_db.select('PRAGMA table_info($table)').every((column) => column['name'] != name)) {
      _db.execute('ALTER TABLE $table ADD COLUMN $name $type');
    }
  }

  void close() => _db.close();

  /// Whether faces may be looked for and put into groups (`FaceConsent` of the iPhone app). null: nobody has answered yet
  bool? get mayFindPeople => _isChosen('people');
  void setMayFindPeople(bool isAllowed) => _choose('people', isAllowed ? 1 : 0);

  /// Whether pictures are looked at
  bool get isOn => _isChosen('look') ?? true;
  set isOn(bool isOn) => _choose('look', isOn ? 1 : 0);

  bool get isOnlyCharging => _isChosen('charger') ?? false;
  set isOnlyCharging(bool isOnly) => _choose('charger', isOnly ? 1 : 0);

  /// The face model the groups were formed with
  int? get sortedWith => _choice('sorted');
  set sortedWith(int? model) => _choose('sorted', model!);

  int? _choice(String name) =>
      _db.select('SELECT value FROM choice WHERE name = ?', [name]).firstOrNull?['value'] as int?;

  bool? _isChosen(String name) => switch (_choice(name)) {
    null => null,
    final value => value == 1,
  };

  void _choose(String name, int value) =>
      _db.execute('INSERT OR REPLACE INTO choice (name, value) VALUES (?, ?)', [name, value]);

  bool get hasPeople => _db.select('SELECT 1 FROM face UNION ALL SELECT 1 FROM person LIMIT 1').isNotEmpty;

  /// Every face, group, name and correction, for good. What else is on the pictures stays.
  void forgetPeople() {
    _together(() {
      for (final table in ['face', 'person', 'told_face', 'joined', 'unnamed', 'people_group']) {
        _db.execute('DELETE FROM $table');
      }
      _db.execute('UPDATE picture SET without_faces = 1');
    });
    // (deleted rows stay readable in the file until then)
    _db.execute('VACUUM');
    _db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  void clear() {
    _db.execute(
      'DELETE FROM picture; DELETE FROM face; DELETE FROM person; DELETE FROM phone_photo; '
      'DELETE FROM told_face; DELETE FROM joined; DELETE FROM unnamed; DELETE FROM people_group;',
    );
    _vectors.clear();
    _texts = null;
  }

  T _together<T>(T Function() change) {
    _db.execute('BEGIN');
    try {
      final result = change();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // Vectors

  /// One byte a number, scaled to the largest one; the angle changes by next to nothing.
  static Int8List pack(Float32List vector) {
    final top = vector.fold(1e-9, (top, value) => max(top, value.abs()));
    return Int8List.fromList([for (final value in vector) (value / top * 127).round()]);
  }

  static Float32List unpack(Int8List packed) {
    final length = sqrt(packed.fold(0.0, (sum, value) => sum + value * value));
    return Float32List.fromList([for (final value in packed) length == 0 ? 0 : value / length]);
  }

  // Photos that are only on this phone

  /// Their numbers here, all below zero, by the content (base64 of the SHA-256)
  Map<String, int> phonePhotos() => {
    for (final row in _db.select('SELECT id, checksum FROM phone_photo'))
      row['checksum'] as String: -(row['id'] as int),
  };

  Map<String, int> addPhonePhotos(Iterable<String> checksums) => _together(() {
    for (final checksum in checksums) {
      _db.execute('INSERT OR IGNORE INTO phone_photo (checksum) VALUES (?)', [checksum]);
    }
    return phonePhotos();
  });

  void forgetPhonePhotos(Iterable<int> entries) {
    forget(entries);
    _together(() {
      for (final entry in entries) {
        _db.execute('DELETE FROM phone_photo WHERE id = ?', [-entry]);
      }
    });
  }

  /// The content of every picture that was looked at, as far as known
  Map<int, String?> checksums() => {
    for (final row in _db.select('SELECT entry, checksum FROM picture'))
      row['entry'] as int: row['checksum'] as String?,
  };

  void setChecksums(Map<int, String> checksums) => _together(() {
    checksums.forEach((entry, checksum) {
      _db.execute('UPDATE picture SET checksum = ? WHERE entry = ?', [checksum, entry]);
    });
  });

  /// The same photo has another number now: [from] → [to], with the size of its file. What was seen of it, the people
  /// and what somebody said about them go with it.
  void move(Map<int, ({int entry, int size})> photos) => _together(() {
    photos.forEach((from, to) {
      if (_db.select('SELECT 1 FROM picture WHERE entry = ?', [to.entry]).isNotEmpty) {
        // looked at as well meanwhile: what somebody said stays
        bool isShaped(int entry) =>
            faces(entry: entry, withVectors: false).any((face) => face.isManual || face.notPeople.isNotEmpty);
        final other = isShaped(from) && !isShaped(to.entry) ? to.entry : from;
        _db.execute('DELETE FROM face WHERE entry = ?', [other]);
        _db.execute('DELETE FROM picture WHERE entry = ?', [from]);
      } else {
        _db.execute('UPDATE picture SET entry = ?, size = ? WHERE entry = ?', [to.entry, to.size, from]);
        if (_vectors.remove(from) case final vector?) {
          _vectors[to.entry] = vector;
        }
      }
      _vectors.remove(from);
      _db.execute('UPDATE face SET entry = ? WHERE entry = ?', [to.entry, from]);
      _db.execute('UPDATE person SET cover = ? WHERE cover = ?', [to.entry, from]);
      if (from < 0) {
        _db.execute('DELETE FROM phone_photo WHERE id = ?', [-from]);
      }
    });
    _texts = null;
  });

  // Pictures

  /// entry → its size then, the longer side of the picture that was looked at, and whether faces were looked for
  Map<int, ({int size, int edge, bool withFaces})> done() => {
    for (final row in _db.select('SELECT entry, size, edge, without_faces FROM picture WHERE version = ?', [version]))
      row['entry'] as int: (size: row['size'] as int, edge: row['edge'] as int, withFaces: row['without_faces'] == 0),
  };

  /// [withFaces]: false if nobody looked for any; those known before stay
  void put(
    int entry,
    int size,
    int edge,
    SeenPicture seen, {
    String? checksum,
    bool withFaces = true,
    bool? hasCode,
  }) => _together(() {
    final vector = pack(seen.vector);
    final text = seen.lines.map((line) => line.text).join('\n');
    _db.execute(
      'INSERT OR REPLACE INTO picture (entry, size, version, edge, vector, text, boxes, checksum, without_faces, has_code) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        entry,
        size,
        version,
        edge,
        Uint8List.sublistView(vector),
        text,
        jsonEncode([
          for (final line in seen.lines) [...line.corners, line.score].map((value) => (value * 10000).round()).toList(),
        ]),
        checksum,
        if (withFaces) 0 else 1,
        if (hasCode == null) null else hasCode ? 1 : 0,
      ],
    );
    _vectors[entry] = vector;
    if (text.isEmpty) {
      _texts?.remove(entry);
    } else {
      _texts?[entry] = fold(text);
    }
    if (!withFaces) {
      return;
    }
    // a face that was there before keeps its person: the best overlaps first, one to one
    final before = faces(entry: entry);
    final pairs = [
      for (final old in before)
        for (final face in seen.faces)
          if (_isSame(old, face)) (old: old, face: face, share: _share(old, face)),
    ]..sort((a, b) => b.share.compareTo(a.share));
    final oldOf = <SeenFace, KnownFace>{};
    for (final (:old, :face, share: _) in pairs) {
      if (!oldOf.containsKey(face) && !oldOf.containsValue(old)) {
        oldOf[face] = old;
      }
    }
    _db.execute('DELETE FROM face WHERE entry = ?', [entry]);
    // one that is not found again stays if it is somebody's, or somebody said who it is not
    for (final old in before.where((old) => old.isPlaced && !oldOf.containsValue(old))) {
      _insert(entry, old.seen, old);
    }
    for (final face in seen.faces) {
      _insert(entry, face, oldOf[face]);
    }
    if (checksum != null) {
      _applyTold(entry, checksum);
    }
  });

  static bool _isSame(KnownFace a, SeenFace b) {
    final across = min(a.x + a.width, b.x + b.width) - max(a.x, b.x);
    final down = min(a.y + a.height, b.y + b.height) - max(a.y, b.y);
    return across > 0 && down > 0 && across * down >= 0.4 * min(a.width * a.height, b.width * b.height);
  }

  static double _share(KnownFace a, SeenFace b) {
    final across = max(0, min(a.x + a.width, b.x + b.width) - max(a.x, b.x));
    final down = max(0, min(a.y + a.height, b.y + b.height) - max(a.y, b.y));
    return across * down / (a.width * a.height + b.width * b.height - across * down);
  }

  /// (what says who it is stays if the model could not tell this time)
  void _insert(int entry, SeenFace face, KnownFace? same) => _db.execute(
    'INSERT INTO face (id, entry, x, y, width, height, quality, vector, person, manual, not_people) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      same?.id,
      entry,
      face.x,
      face.y,
      face.width,
      face.height,
      face.quality,
      switch (face.vector ?? same?.vector) {
        final vector? => Uint8List.sublistView(pack(vector)),
        null => null,
      },
      same?.person,
      if (same?.isManual ?? false) 1 else 0,
      jsonEncode((same?.notPeople ?? const {}).toList()),
    ],
  );

  /// Files that are no longer in the library
  void forget(Iterable<int> entries) => _together(() {
    for (final entry in entries) {
      _db
        ..execute('DELETE FROM picture WHERE entry = ?', [entry])
        ..execute('DELETE FROM face WHERE entry = ?', [entry]);
      _vectors.remove(entry);
      _texts?.remove(entry);
    }
  });

  // Search

  /// Below this a picture is not about the sentence (measured: 0.22 to 0.31 for the right one, up to 0.19 for others);
  /// and it must be close to the best one, so that a vague sentence does not list the whole library.
  static const _minimum = 0.2;
  static const _window = 0.07;

  /// entry → how well it fits
  Map<int, double> like(Float32List wanted, {double minimum = _minimum, double window = _window}) {
    final packed = pack(wanted);
    final length = sqrt(packed.fold(0, (sum, value) => sum + value * value));
    final scores = <int, double>{};
    var best = 0.0;
    _vectors.forEach((entry, vector) {
      var sum = 0;
      var own = 0;
      for (var i = 0; i < vector.length; i++) {
        final value = vector[i];
        sum += value * packed[i];
        own += value * value;
      }
      final score = sum / (length * sqrt(own));
      if (score >= minimum) {
        scores[entry] = score;
        best = max(best, score);
      }
    });
    return scores..removeWhere((_, score) => score < best - window);
  }

  Float32List? vector(int entry) => switch (_vectors[entry]) {
    null => null,
    final packed => unpack(packed),
  };

  static String fold(String text) => foldText(text);

  /// Text on the pictures, small letters without accents
  Map<int, String> get texts => _texts ??= {
    for (final row in _db.select("SELECT entry, text FROM picture WHERE text != ''"))
      row['entry'] as int: fold(row['text'] as String),
  };

  /// Whether there is a QR code on them, for those where somebody looked
  Map<int, bool> get codes => {
    for (final row in _db.select('SELECT entry, has_code FROM picture WHERE has_code IS NOT NULL'))
      row['entry'] as int: row['has_code'] == 1,
  };

  /// Where the lines of text are, by entry
  Map<int, List<SeenLine>> lines() => {
    for (final row in _db.select("SELECT entry, text, boxes FROM picture WHERE text != ''"))
      row['entry'] as int: [
        for (final (i, text) in (row['text'] as String).split('\n').indexed)
          if ((jsonDecode(row['boxes'] as String) as List)[i] case final List box)
            (
              text: text,
              corners: [for (final value in box.take(8)) (value as int) / 10000],
              score: (box[8] as int) / 10000,
            ),
      ],
  };

  // People

  List<KnownFace> faces({int? entry, String? person, bool withVectors = true}) {
    final (where, values) = switch ((entry, person)) {
      (final int entry, _) => ('WHERE entry = ?', <Object?>[entry]),
      (_, final String person) => ('WHERE person = ?', <Object?>[person]),
      _ => ('', const <Object?>[]),
    };
    final columns = withVectors ? '*' : 'id, entry, x, y, width, height, quality, person, manual, not_people';
    return [
      for (final row in _db.select('SELECT $columns FROM face $where ORDER BY id', values))
        KnownFace(
          id: row['id'] as int,
          photo: row['entry'] as int,
          x: row['x'] as double,
          y: row['y'] as double,
          width: row['width'] as double,
          height: row['height'] as double,
          quality: row['quality'] as double,
          vector: switch (withVectors ? row['vector'] : null) {
            final Uint8List packed => unpack(Int8List.sublistView(packed)),
            _ => null,
          },
          person: row['person'] as String?,
          isManual: row['manual'] == 1,
          notPeople: (jsonDecode(row['not_people'] as String) as List).cast<String>().toSet(),
        ),
    ];
  }

  List<KnownPerson> people() => [
    for (final row in _db.select('SELECT * FROM person ORDER BY id'))
      KnownPerson(
        id: row['id'] as String,
        name: row['name'] as String,
        birthDate: DateTime.tryParse('${row['birth_date'] ?? ''}'),
        isHidden: row['hidden'] == 1,
        isFavorite: row['favorite'] == 1,
        cover: row['cover'] as int?,
        notPeople: (jsonDecode(row['not_people'] as String) as List).cast<String>().toSet(),
        created: DateTime.fromMillisecondsSinceEpoch(row['created'] as int, isUtc: true),
        changed: DateTime.fromMillisecondsSinceEpoch(row['changed'] as int, isUtc: true),
      ),
  ];

  static String newId() {
    final source = Random.secure();
    String hex(int digits) => [for (var i = 0; i < digits; i++) source.nextInt(16).toRadixString(16)].join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-a${hex(3)}-${hex(12)}';
  }

  /// What [PeopleSorter] decided. A face somebody changed in the meantime stays as it is.
  void apply(PeopleChanges changes, DateTime now) => _together(() {
    final time = now.millisecondsSinceEpoch;
    for (final id in changes.made) {
      _db.execute('INSERT INTO person (id, created, changed) VALUES (?, ?, ?)', [id, time, time]);
    }
    // (one that somebody moved meanwhile stays where it is)
    changes.released.forEach((face, person) {
      _db.execute('UPDATE face SET person = NULL WHERE id = ? AND person = ? AND manual = 0', [face, person]);
    });
    changes.given.forEach((face, person) {
      _db.execute(
        'UPDATE face SET person = ? WHERE id = ? AND person IS NULL AND manual = 0 '
        'AND EXISTS (SELECT 1 FROM person WHERE id = ?)',
        [person, face, person],
      );
    });
    changes.joined.forEach((from, into) => _join(from, into, time, isManual: false));
    _db.execute(
      "DELETE FROM person WHERE name = '' AND birth_date IS NULL AND hidden = 0 AND favorite = 0 AND cover IS NULL "
      'AND NOT EXISTS (SELECT 1 FROM face WHERE person = person.id)',
    );
  });

  void _join(String from, String into, int time, {required bool isManual}) {
    if (_db.select('SELECT 1 FROM person WHERE id = ?', [into]).isEmpty) {
      return;
    }
    _db
      ..execute('UPDATE face SET person = ?${isManual ? ', manual = 1' : ''} WHERE person = ?', [into, from])
      ..execute("UPDATE face SET not_people = replace(not_people, ?, ?) WHERE not_people != '[]'", [from, into])
      ..execute("UPDATE person SET not_people = replace(not_people, ?, ?) WHERE not_people != '[]'", [from, into])
      ..execute('DELETE FROM person WHERE id = ?', [from])
      ..execute('INSERT OR REPLACE INTO joined (id, target) VALUES (?, ?)', [from, into])
      ..execute('UPDATE person SET changed = ? WHERE id = ?', [time, into]);
    for (final row in _db.select('SELECT id, people FROM people_group')) {
      final people = (jsonDecode(row['people'] as String) as List).cast<String>();
      if (people.contains(from)) {
        final now = {for (final id in people) id == from ? into : id};
        _db.execute(
          now.length < 2 ? 'DELETE FROM people_group WHERE id = ?' : 'UPDATE people_group SET people = ? WHERE id = ?',
          [if (now.length >= 2) jsonEncode(now.toList()), row['id']],
        );
      }
    }
  }

  T _byHand<T>(T Function() change) {
    final result = change();
    changedByHand?.call();
    return result;
  }

  /// Somebody says that these are all the same person. The one that stays keeps its name, or gets the first one there is.
  void merge(String into, Iterable<String> others, DateTime now) =>
      _byHand(() => _together(() => _merge(into, others, now)));

  void _merge(String into, Iterable<String> others, DateTime now) {
    final known = {for (final person in people()) person.id: person};
    if (!known.containsKey(into)) {
      return;
    }
    final parts = others.where((id) => id != into && known.containsKey(id)).toList();
    final name = [into, ...parts].map((id) => known[id]!.name).where((name) => name.isNotEmpty).firstOrNull;
    final birth = [into, ...parts].map((id) => known[id]!.birthDate).nonNulls.firstOrNull;
    final all = [into, ...parts].map((id) => known[id]!);
    for (final from in parts) {
      _join(from, into, now.millisecondsSinceEpoch, isManual: true);
    }
    _change(
      into,
      now,
      name: name,
      birthDate: birth,
      isFavorite: all.any((person) => person.isFavorite) ? true : null,
      cover: all.map((person) => person.cover).nonNulls.firstOrNull,
    );
  }

  /// [cover]: the photo that is their picture from now on
  void change(
    String person,
    DateTime now, {
    String? name,
    DateTime? birthDate,
    bool? isHidden,
    bool? isFavorite,
    int? cover,
  }) => _byHand(
    () => _together(
      () => _change(
        person,
        now,
        name: name,
        birthDate: birthDate,
        isHidden: isHidden,
        isFavorite: isFavorite,
        cover: cover,
      ),
    ),
  );

  void _change(
    String person,
    DateTime now, {
    String? name,
    DateTime? birthDate,
    bool? isHidden,
    bool? isFavorite,
    int? cover,
  }) {
    if (name != null) {
      // a name that was taken away does not come back from a copy
      _db.execute(name.isEmpty ? 'INSERT OR IGNORE INTO unnamed (id) VALUES (?)' : 'DELETE FROM unnamed WHERE id = ?', [
        person,
      ]);
    }
    _db.execute(
      'UPDATE person SET name = coalesce(?, name), birth_date = coalesce(?, birth_date), hidden = coalesce(?, hidden), '
      'favorite = coalesce(?, favorite), cover = coalesce(?, cover), changed = ? WHERE id = ?',
      [
        name,
        birthDate?.toIso8601String().substring(0, 10),
        if (isHidden == null) null else isHidden ? 1 : 0,
        if (isFavorite == null) null else isFavorite ? 1 : 0,
        cover,
        now.millisecondsSinceEpoch,
        person,
      ],
    );
  }

  /// Somebody says that this person is not on these pictures.
  void remove(String person, Iterable<int> entries, DateTime now) =>
      _byHand(() => _together(() => _remove(person, entries, now)));

  void _remove(String person, Iterable<int> entries, DateTime now) {
    for (final entry in entries) {
      for (final face in faces(entry: entry).where((face) => face.person == person)) {
        _db.execute('UPDATE face SET person = NULL, manual = 0, not_people = ? WHERE id = ?', [
          jsonEncode([...face.notPeople, person]),
          face.id,
        ]);
      }
    }
    _db.execute('UPDATE person SET changed = ? WHERE id = ?', [now.millisecondsSinceEpoch, person]);
  }

  /// Somebody says that these are not [person]: whole groups, and faces nobody has. They are not asked about again.
  void refuse(String person, {Iterable<String> people = const [], Iterable<int> faces = const []}) =>
      _byHand(() => _together(() => _refuse(person, people, faces)));

  void _refuse(String person, Iterable<String> people, Iterable<int> faces) {
    for (final (table, id, not) in [
      if (people.isNotEmpty) ('person', person as Object, people),
      for (final face in faces) ('face', face, [person]),
    ]) {
      final row = _db.select('SELECT not_people FROM $table WHERE id = ?', [id]).firstOrNull;
      if (row != null) {
        final all = {...(jsonDecode(row['not_people'] as String) as List).cast<String>(), ...not};
        _db.execute('UPDATE $table SET not_people = ? WHERE id = ?', [jsonEncode(all.toList()), id]);
      }
    }
  }

  // Groups of people

  /// Those somebody made or named, the newest first; and the ones they don't want (by [PeopleMore.key])
  ({List<PeopleGroup> made, Set<String> removed}) groups() {
    final rows = _db.select('SELECT * FROM people_group ORDER BY created DESC, id');
    List<String> people(Row row) => (jsonDecode(row['people'] as String) as List).cast<String>();
    return (
      made: [
        for (final row in rows)
          if (row['removed'] == 0) (id: row['id'] as String, people: people(row), name: row['name'] as String?),
      ],
      removed: {
        for (final row in rows)
          if (row['removed'] == 1) PeopleMore.key(people(row)),
      },
    );
  }

  /// Makes a group of these people, or names or removes the one there is.
  void changeGroup(List<String> people, DateTime now, {String? name, bool isRemoved = false}) {
    if (people.length < 2) {
      return;
    }
    final key = PeopleMore.key(people);
    final before = _db
        .select('SELECT * FROM people_group')
        .where((row) => PeopleMore.key((jsonDecode(row['people'] as String) as List).cast<String>()) == key)
        .firstOrNull;
    _db.execute('INSERT OR REPLACE INTO people_group (id, people, name, removed, created) VALUES (?, ?, ?, ?, ?)', [
      before?['id'] ?? newId(),
      jsonEncode(people),
      if (isRemoved) null else name ?? before?['name'],
      if (isRemoved) 1 else 0,
      before?['created'] ?? now.millisecondsSinceEpoch,
    ]);
  }

  // Changes somebody else makes for the person, which can be taken back

  /// These faces are [person], as if somebody had said so. `create`: makes the person, with this name.
  void assign(Iterable<int> faces, String person, DateTime now, {String? create}) =>
      _byHand(() => _together(() => _assign(faces, person, now, create)));

  void _assign(Iterable<int> faces, String person, DateTime now, String? create) {
    final time = now.millisecondsSinceEpoch;
    if (create != null) {
      _db.execute('INSERT OR IGNORE INTO person (id, name, created, changed) VALUES (?, ?, ?, ?)', [
        person,
        create,
        time,
        time,
      ]);
    }
    for (final face in faces) {
      _db.execute('UPDATE face SET person = ?, manual = 1 WHERE id = ?', [person, face]);
    }
    _db.execute('UPDATE person SET changed = ? WHERE id = ?', [time, person]);
  }

  Map<int, List<Object?>> _faceRows() => {
    for (final row in _db.select('SELECT id, person, manual, not_people FROM face'))
      row['id'] as int: [row['person'], row['manual'], row['not_people']],
  };

  /// (what is kept to take something back from before has only the first four)
  static const _personColumns = ['name', 'birth_date', 'hidden', 'created', 'favorite', 'cover', 'not_people'];

  Map<String, List<Object?>> _personRows([int count = 7]) => {
    for (final row in _db.select('SELECT * FROM person'))
      row['id'] as String: [for (final column in _personColumns.take(count)) row[column]],
  };

  /// Does [change] and returns what [takeBack] needs; null: it changed nothing.
  Map<String, Object?>? remembered(void Function() change) {
    final (faces, people) = (_faceRows(), _personRows());
    change();
    final (facesNow, peopleNow) = (_faceRows(), _personRows());
    bool isSame(List<Object?>? a, List<Object?>? b) => jsonEncode(a) == jsonEncode(b);
    final undo = {
      'faces': [
        for (final MapEntry(key: id, value: was) in faces.entries)
          if (!isSame(was, facesNow[id])) {'id': id, 'was': was, 'now': facesNow[id]},
      ],
      'people': [
        for (final id in {...people.keys, ...peopleNow.keys})
          if (!isSame(people[id], peopleNow[id])) {'id': id, 'was': people[id], 'now': peopleNow[id]},
      ],
    };
    return undo.values.every((changes) => changes.isEmpty) ? null : undo;
  }

  /// How many faces and people are as they were again. One that was changed since stays as it is.
  int takeBack(Map<String, dynamic> undo, DateTime now) => _byHand(() => _together(() => _takeBack(undo, now)));

  int _takeBack(Map<String, dynamic> undo, DateTime now) {
    var count = 0;
    final time = now.millisecondsSinceEpoch;
    // first the people who are missing: a face needs somebody to go back to
    final people = (undo['people'] as List).cast<Map<String, dynamic>>();
    for (final {'id': id as String, 'was': was as List?, 'now': after as List?} in people) {
      final present = _personRows(after?.length ?? 7)[id];
      if (was != null && after == null && present == null) {
        _db.execute(
          'INSERT INTO person (id, changed, ${_personColumns.take(was.length).join(', ')}) '
          'VALUES (?, ?, ${List.filled(was.length, '?').join(', ')})',
          [id, time, ...was],
        );
        count++;
      } else if (was != null && after != null && jsonEncode(present) == jsonEncode(after)) {
        _db.execute(
          'UPDATE person SET ${_personColumns.take(was.length).map((name) => '$name = ?').join(', ')}, changed = ? '
          'WHERE id = ?',
          [...was, time, id],
        );
        count++;
      }
    }
    final (faces, known) = (_faceRows(), _personRows());
    for (final {'id': id as int, 'was': was as List, 'now': after as List?}
        in (undo['faces'] as List).cast<Map<String, dynamic>>()) {
      if (after == null || jsonEncode(faces[id]) != jsonEncode(after) || was[0] != null && !known.containsKey(was[0])) {
        continue;
      }
      _db.execute('UPDATE face SET person = ?, manual = ?, not_people = ? WHERE id = ?', [...was, id]);
      count++;
    }
    // somebody made for this, now without a photo
    for (final {'id': id as String, 'was': was as List?, 'now': after as List?} in people) {
      if (was == null && jsonEncode(_personRows(after?.length ?? 7)[id]) == jsonEncode(after)) {
        _db.execute('DELETE FROM person WHERE id = ? AND NOT EXISTS (SELECT 1 FROM face WHERE person = ?)', [id, id]);
        count += _db.updatedRows;
      }
    }
    return count;
  }

  // From a copy in Drime

  /// Who [id] is here: the one it became part of, or null if nobody knows
  String? here(String id) {
    var now = id;
    for (var i = 0; i < 20; i++) {
      if (_db.select('SELECT 1 FROM person WHERE id = ?', [now]).isNotEmpty) {
        return now;
      }
      final joined = _db.select('SELECT target FROM joined WHERE id = ?', [now]);
      if (joined.isEmpty) {
        return null;
      }
      now = joined.first['target'] as String;
    }
    return null;
  }

  static final _isPerson = RegExp(r'^[0-9A-Za-z-]{1,100}$');

  /// Takes over people of another device or an earlier installation: what was given or taken away here stays.
  /// [used]: those without a name who are on a photo here
  void adoptPeople(List<Object?> people, Set<String> used, DateTime now) => _together(() {
    final time = now.millisecondsSinceEpoch;
    for (final person in people) {
      if (person is! Map || person['id'] is! String || !_isPerson.hasMatch(person['id'] as String)) {
        continue;
      }
      final id = person['id'] as String;
      final name = '${person['name'] ?? ''}'.trim();
      final birth = DateTime.tryParse('${person['birthDate'] ?? ''}')?.toIso8601String().substring(0, 10);
      if (_db.select('SELECT 1 FROM person WHERE id = ?', [id]).isNotEmpty) {
        if (name.isNotEmpty) {
          _db.execute(
            "UPDATE person SET name = ?, birth_date = coalesce(birth_date, ?), changed = ? WHERE id = ? AND name = '' "
            'AND NOT EXISTS (SELECT 1 FROM unnamed WHERE id = person.id)',
            [name, birth, time, id],
          );
        }
      } else if ((name.isNotEmpty || person['hidden'] == true || person['favorite'] == true || used.contains(id)) &&
          here(id) == null) {
        final created = AnalysisParts.fromApple(person['created']).millisecondsSinceEpoch;
        _db.execute(
          'INSERT INTO person (id, name, birth_date, hidden, favorite, created, changed) VALUES (?, ?, ?, ?, ?, ?, ?)',
          [
            id,
            name,
            birth,
            if (person['hidden'] == true) 1 else 0,
            if (person['favorite'] == true) 1 else 0,
            created,
            time,
          ],
        );
      }
    }
  });

  /// Takes over what this app saw on a photo before, or on another phone, with the faces if [faces] is given. Without them
  /// the photo is found at once, and still looked at if people are wanted. false: this phone looked at it already
  bool adoptPicture(
    int entry,
    int size,
    String checksum,
    Map<String, dynamic> item,
    Int8List vector,
    List<Object?>? faces,
  ) {
    final before = _db.select('SELECT edge FROM picture WHERE entry = ? AND version = ?', [entry, version]);
    if (before.isNotEmpty && (before.first['edge'] as int > 0 || faces == null)) {
      return false;
    }
    // nobody wants faces to be looked for
    final isEnough = !(mayFindPeople ?? false);
    final text = '${item['text'] ?? ''}';
    final boxes = item['boxes'];
    final isWhole =
        boxes is List &&
        (text.isEmpty ? boxes.isEmpty : boxes.length == text.split('\n').length) &&
        boxes.every((box) => box is List && box.length == 9 && box.every((value) => value is int));
    _db.execute(
      'INSERT OR REPLACE INTO picture (entry, size, version, edge, vector, text, boxes, checksum, without_faces) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        entry,
        size,
        version,
        // (text without its place on the picture: looked at again as well)
        if (faces == null && !isEnough || !isWhole) 0 else item['edge'] as int? ?? 1,
        Uint8List.sublistView(vector),
        isWhole ? text : '',
        if (isWhole) jsonEncode(boxes) else '[]',
        checksum,
        if (faces == null) 1 else 0,
      ],
    );
    _vectors[entry] = vector;
    _texts?.remove(entry);
    if (isWhole && text.isNotEmpty) {
      _texts?[entry] = fold(text);
    }
    if (faces != null && this.faces(entry: entry, withVectors: false).isEmpty) {
      for (final face in faces) {
        if (_told(face) case (
          :final x,
          :final y,
          :final width,
          :final height,
          :final person,
          :final isManual,
          :final not,
        )) {
          final told = face! as Map;
          final vector = told['k'] == AnalysisParts.faceModel ? AnalysisParts.unpackFace(told['v']) : null;
          _db.execute(
            'INSERT INTO face (entry, x, y, width, height, quality, vector, person, manual, not_people) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              entry,
              x,
              y,
              width,
              height,
              (told['q'] as num?)?.toDouble() ?? 0,
              vector == null ? null : Uint8List.sublistView(vector),
              person,
              if (isManual && person != null) 1 else 0,
              jsonEncode(not),
            ],
          );
        }
      }
    }
    return true;
  }

  ({double x, double y, double width, double height, String? person, bool isManual, List<String> not})? _told(
    Object? face,
  ) {
    if (face is! Map ||
        [
          for (final key in ['x', 'y', 'w', 'h']) face[key],
        ].any((value) => value is! num)) {
      return null;
    }
    double number(String key) => (face[key]! as num).toDouble();
    final person = face['p'];
    return (
      x: number('x'),
      y: number('y'),
      width: number('w'),
      height: number('h'),
      person: person is String ? here(person) : null,
      isManual: face['m'] == true,
      not: [
        for (final id in face['r'] as List? ?? const [])
          if (id is String) here(id) ?? id,
      ],
    );
  }

  /// Who is on a photo, as another device says: whose faces it found here has no person get theirs. If it was not looked at
  /// here yet, that waits until then.
  void tellFaces(int? entry, String checksum, List<Object?> faces) {
    _db.execute('DELETE FROM told_face WHERE checksum = ?', [checksum]);
    for (final face in faces) {
      if (_told(face) case (
        :final x,
        :final y,
        :final width,
        :final height,
        :final person,
        :final isManual,
        :final not,
      ) when person != null || not.isNotEmpty) {
        _db.execute(
          'INSERT INTO told_face (checksum, x, y, width, height, person, manual, not_people) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
          [checksum, x, y, width, height, person, if (isManual) 1 else 0, jsonEncode(not)],
        );
      }
    }
    if (entry != null && _db.select('SELECT 1 FROM picture WHERE entry = ? AND edge > 0', [entry]).isNotEmpty) {
      _applyTold(entry, checksum);
    }
  }

  void _applyTold(int entry, String checksum) {
    final told = _db.select('SELECT * FROM told_face WHERE checksum = ?', [checksum]);
    if (told.isEmpty) {
      return;
    }
    final own = faces(entry: entry, withVectors: false);
    final on = {for (final face in own) ?face.person};
    bool isKnown(String id) => _db.select(
      "SELECT 1 FROM person WHERE id = ? AND (name <> '' OR birth_date IS NOT NULL OR hidden = 1 "
      'OR EXISTS (SELECT 1 FROM unnamed WHERE id = person.id))',
      [id],
    ).isNotEmpty;
    for (final row in told) {
      final seen = SeenFace(
        x: row['x'] as double,
        y: row['y'] as double,
        width: row['width'] as double,
        height: row['height'] as double,
        quality: 0,
      );
      final face = own.where((face) => _isSame(face, seen)).firstOrNull;
      if (face == null || face.isManual || face.notPeople.isNotEmpty) {
        continue;
      }
      final person = switch (row['person']) {
        final String id => here(id),
        _ => null,
      };
      final not = (jsonDecode(row['not_people'] as String) as List).cast<String>();
      // A group this phone made itself, which nobody has named, gives way to somebody who is known.
      if (face.person case final group? when group != person) {
        if (isKnown(group) || (person == null ? not.isEmpty : !isKnown(person))) {
          continue;
        }
        _db.execute('UPDATE face SET person = NULL WHERE id = ?', [face.id]);
        on.remove(group);
      }
      if (person != null && on.add(person)) {
        _db.execute('UPDATE face SET person = ?, manual = ?, not_people = ? WHERE id = ?', [
          person,
          row['manual'],
          jsonEncode(not),
          face.id,
        ]);
      } else if (not.isNotEmpty) {
        _db.execute('UPDATE face SET not_people = ? WHERE id = ?', [jsonEncode(not), face.id]);
      }
    }
    _db.execute('DELETE FROM told_face WHERE checksum = ?', [checksum]);
  }

  /// Several changes as one, which is much quicker
  void together(void Function() change) => _together(change);
}
