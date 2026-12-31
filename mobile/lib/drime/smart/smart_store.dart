import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/people.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';
import 'package:sqlite3/sqlite3.dart';

/// What the models said about the pictures, and the people somebody named. On this phone only.
///
/// Names and corrections are the person's: tables and columns are only ever added.
class SmartStore {
  /// Raised when pictures have to be looked at again. That takes a night.
  static const version = 1;

  final Database _db;

  /// Of all pictures, ready to be compared with a sentence
  final Map<int, Int8List> _vectors = {};
  Map<int, String>? _texts;

  SmartStore(String path) : _db = sqlite3.open(path) {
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
    ''');
    if (_db.select('PRAGMA table_info(picture)').every((column) => column['name'] != 'checksum')) {
      _db.execute('ALTER TABLE picture ADD COLUMN checksum TEXT');
    }
    for (final row in _db.select('SELECT entry, vector FROM picture WHERE vector IS NOT NULL')) {
      _vectors[row['entry'] as int] = Int8List.sublistView(row['vector'] as Uint8List);
    }
  }

  void close() => _db.close();

  void clear() {
    _db.execute('DELETE FROM picture; DELETE FROM face; DELETE FROM person; DELETE FROM phone_photo;');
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
      if (from < 0) {
        _db.execute('DELETE FROM phone_photo WHERE id = ?', [-from]);
      }
    });
    _texts = null;
  });

  // Pictures

  /// entry → its size then, and the longer side of the picture that was looked at
  Map<int, ({int size, int edge})> done() => {
    for (final row in _db.select('SELECT entry, size, edge FROM picture WHERE version = ?', [version]))
      row['entry'] as int: (size: row['size'] as int, edge: row['edge'] as int),
  };

  void put(int entry, int size, int edge, SeenPicture seen, {String? checksum}) => _together(() {
    final vector = pack(seen.vector);
    final text = seen.lines.map((line) => line.text).join('\n');
    _db.execute(
      'INSERT OR REPLACE INTO picture (entry, size, version, edge, vector, text, boxes, checksum) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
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
      ],
    );
    _vectors[entry] = vector;
    if (text.isEmpty) {
      _texts?.remove(entry);
    } else {
      _texts?[entry] = fold(text);
    }
    // a face that was there before keeps its person
    final before = faces(entry: entry);
    _db.execute('DELETE FROM face WHERE entry = ?', [entry]);
    for (final face in seen.faces) {
      final same = before.where((old) => _isSame(old, face)).firstOrNull;
      before.remove(same);
      _insert(entry, face, same);
    }
    for (final old in before.where((old) => old.isManual)) {
      _insert(
        entry,
        SeenFace(x: old.x, y: old.y, width: old.width, height: old.height, quality: old.quality, vector: old.vector),
        old,
      );
    }
  });

  static bool _isSame(KnownFace a, SeenFace b) {
    final across = min(a.x + a.width, b.x + b.width) - max(a.x, b.x);
    final down = min(a.y + a.height, b.y + b.height) - max(a.y, b.y);
    return across > 0 && down > 0 && across * down >= 0.4 * min(a.width * a.height, b.width * b.height);
  }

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
      face.vector == null ? null : Uint8List.sublistView(pack(face.vector!)),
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

  static final _accents = {
    for (final (i, letter) in 'àáâãäåèéêëìíîïòóôõöùúûüñçý'.split('').indexed) letter: 'aaaaaaeeeeiiiiooooouuuuncy'[i],
  };

  static String fold(String text) =>
      text.toLowerCase().replaceAllMapped(RegExp('[à-ý]'), (match) => _accents[match[0]] ?? match[0]!);

  /// Text on the pictures, small letters without accents
  Map<int, String> get texts => _texts ??= {
    for (final row in _db.select("SELECT entry, text FROM picture WHERE text != ''"))
      row['entry'] as int: fold(row['text'] as String),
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
    changes.given.forEach((face, person) {
      _db.execute(
        'UPDATE face SET person = ? WHERE id = ? AND person IS NULL AND manual = 0 '
        'AND EXISTS (SELECT 1 FROM person WHERE id = ?)',
        [person, face, person],
      );
    });
    changes.joined.forEach((from, into) => _join(from, into, time, isManual: false));
    _db.execute(
      "DELETE FROM person WHERE name = '' AND birth_date IS NULL AND hidden = 0 "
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
      ..execute('DELETE FROM person WHERE id = ?', [from])
      ..execute('UPDATE person SET changed = ? WHERE id = ?', [time, into]);
  }

  /// Somebody says that these are all the same person. The one that stays keeps its name, or gets the first one there is.
  void merge(String into, Iterable<String> others, DateTime now) => _together(() {
    final known = {for (final person in people()) person.id: person};
    if (!known.containsKey(into)) {
      return;
    }
    final parts = others.where((id) => id != into && known.containsKey(id)).toList();
    final name = [into, ...parts].map((id) => known[id]!.name).where((name) => name.isNotEmpty).firstOrNull;
    final birth = [into, ...parts].map((id) => known[id]!.birthDate).nonNulls.firstOrNull;
    for (final from in parts) {
      _join(from, into, now.millisecondsSinceEpoch, isManual: true);
    }
    change(into, now, name: name, birthDate: birth);
  });

  void change(String person, DateTime now, {String? name, DateTime? birthDate, bool? isHidden}) => _db.execute(
    'UPDATE person SET name = coalesce(?, name), birth_date = coalesce(?, birth_date), hidden = coalesce(?, hidden), '
    'changed = ? WHERE id = ?',
    [
      name,
      birthDate?.toIso8601String().substring(0, 10),
      if (isHidden == null) null else isHidden ? 1 : 0,
      now.millisecondsSinceEpoch,
      person,
    ],
  );

  /// Somebody says that this person is not on these pictures.
  void remove(String person, Iterable<int> entries, DateTime now) => _together(() {
    for (final entry in entries) {
      for (final face in faces(entry: entry).where((face) => face.person == person)) {
        _db.execute('UPDATE face SET person = NULL, manual = 0, not_people = ? WHERE id = ?', [
          jsonEncode([...face.notPeople, person]),
          face.id,
        ]);
      }
    }
    _db.execute('UPDATE person SET changed = ? WHERE id = ?', [now.millisecondsSinceEpoch, person]);
  });

  // Changes somebody else makes for the person, which can be taken back

  /// These faces are [person], as if somebody had said so. `create`: makes the person, with this name.
  void assign(Iterable<int> faces, String person, DateTime now, {String? create}) => _together(() {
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
  });

  Map<int, List<Object?>> _faceRows() => {
    for (final row in _db.select('SELECT id, person, manual, not_people FROM face'))
      row['id'] as int: [row['person'], row['manual'], row['not_people']],
  };

  Map<String, List<Object?>> _personRows() => {
    for (final row in _db.select('SELECT id, name, birth_date, hidden, created FROM person'))
      row['id'] as String: [row['name'], row['birth_date'], row['hidden'], row['created']],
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
  int takeBack(Map<String, dynamic> undo, DateTime now) => _together(() {
    var count = 0;
    final time = now.millisecondsSinceEpoch;
    // first the people who are missing: a face needs somebody to go back to
    final people = (undo['people'] as List).cast<Map<String, dynamic>>();
    for (final {'id': id as String, 'was': was as List?, 'now': after as List?} in people) {
      final present = _personRows()[id];
      if (was != null && after == null && present == null) {
        _db.execute('INSERT INTO person (id, name, birth_date, hidden, created, changed) VALUES (?, ?, ?, ?, ?, ?)', [
          id,
          ...was,
          time,
        ]);
        count++;
      } else if (was != null && after != null && jsonEncode(present) == jsonEncode(after)) {
        _db.execute('UPDATE person SET name = ?, birth_date = ?, hidden = ?, created = ?, changed = ? WHERE id = ?', [
          ...was,
          time,
          id,
        ]);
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
      if (was == null && jsonEncode(_personRows()[id]) == jsonEncode(after)) {
        _db.execute('DELETE FROM person WHERE id = ? AND NOT EXISTS (SELECT 1 FROM face WHERE person = ?)', [id, id]);
        count += _db.updatedRows;
      }
    }
    return count;
  });
}
