import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';

double drimeSeconds(DateTime time) => time.microsecondsSinceEpoch / 1e6;

/// Time of a new change: now, but always after the one it replaces (the clock of another phone may be ahead).
double _after(double? last, DateTime now) => max(drimeSeconds(now), (last ?? 0) + 0.001);

typedef DrimeFlag = ({bool hidden, double at});

/// Which photos are hidden, in the form the iPhone app keeps in "Camera uploads" (`HiddenManifest`, `HiddenState`): the
/// Drime files of every photo that was hidden or shown again, by entry and SHA-256, with the time of the change. For each
/// file the later change counts; at the same time, or in doubt, the photo stays hidden. A photo that Drime does not have
/// yet is in "contents", with its SHA-256 and the time (`docs/devices-format.md` of the iPhone app).
class DrimeHidden {
  static const file = 'drime-photos-hidden.json';

  final Map<int, DrimeFlag> _entries = {};
  final Map<String, DrimeFlag> _hashes = {};
  final Map<int, String> _hashOf = {};

  DrimeHidden();

  DrimeHidden.read(List<DrimeCopy> copies) {
    var newest = 0.0;
    final marked = <String>{};
    for (final copy in copies) {
      final marks = copy.json['marks'];
      if (marks is! List) {
        continue;
      }
      newest = max(newest, copy.written);
      for (final mark in marks.whereType<Map>()) {
        // (the list can be written by hand or by another app: a mark that can't be read doesn't take the others with it)
        final (entry, at, hash) = (mark['e'], mark['t'], mark['s']);
        if (entry is! num) {
          continue;
        }
        final flag = (hidden: mark['h'] != false, at: at is num ? at.toDouble() : 0.0);
        _add(entry.toInt(), hash is String ? hash : null, flag);
        marked.add('$hash'.toLowerCase());
      }
      for (final content in (copy.json['contents'] as List? ?? const []).whereType<Map>()) {
        final (hash, at) = (content['s'], content['t']);
        if (hash is String && hash.isNotEmpty) {
          _later(_hashes, hash.toLowerCase(), (hidden: content['h'] != false, at: at is num ? at.toDouble() : 0.0));
          marked.add(hash.toLowerCase());
        }
      }
    }
    // hidden, but nobody says since when: known by its content only, from a version without "contents". It would come to
    // light when the list is written the next time.
    for (final copy in copies.where((copy) => copy.json['marks'] is List)) {
      for (final hash in (copy.json['hashes'] as List? ?? const []).whereType<String>()) {
        if (!marked.contains(hash.toLowerCase())) {
          _later(_hashes, hash.toLowerCase(), (hidden: true, at: copy.written));
        }
      }
    }
    // a list of version 1 is whole by itself: only the newest counts, and only when it is newer than those of version 2
    final old = copies.where((copy) => copy.json['marks'] is! List).toList()
      ..sort((a, b) => b.written.compareTo(a.written));
    if (old.isEmpty || old.first.written <= newest) {
      return;
    }
    final flag = (hidden: true, at: old.first.written);
    for (final id in (old.first.json['entries'] as List? ?? const []).whereType<num>()) {
      _add(id.toInt(), null, flag);
    }
    for (final hash in (old.first.json['hashes'] as List? ?? const []).whereType<String>()) {
      _later(_hashes, hash.toLowerCase(), flag);
    }
  }

  static bool isFile(String name) => name == file || name == '.$file';

  static bool _later<K>(Map<K, DrimeFlag> map, K key, DrimeFlag flag) {
    final known = map[key];
    if (known != null && (flag.at < known.at || flag.at == known.at && (known.hidden || !flag.hidden))) {
      return false;
    }
    map[key] = flag;
    return true;
  }

  bool _add(int entry, String? hash, DrimeFlag flag) {
    var changed = _later(_entries, entry, flag);
    if (hash != null && hash.isNotEmpty) {
      _hashOf[entry] = hash.toLowerCase();
      changed = _later(_hashes, hash.toLowerCase(), flag) || changed;
    }
    return changed;
  }

  bool get isEmpty => _entries.isEmpty && _hashes.isEmpty;

  /// As in the iPhone app: what is said about the file itself counts. Its content only hides what no mark speaks of, such
  /// as the same photo under another entry after a new upload.
  bool hides(DrimeEntry entry) => (_entries[entry.id] ?? _hashes[entry.fileHash])?.hidden ?? false;

  /// Also of a file that Drime does not have any more
  bool hidesEntry(int id) => _entries[id]?.hidden ?? false;

  Iterable<int> get entries => [
    for (final MapEntry(:key, :value) in _entries.entries)
      if (value.hidden) key,
  ];

  /// Takes over what [other] knows better. true: something changed here.
  bool merge(DrimeHidden other) {
    var changed = false;
    other._entries.forEach((entry, flag) => changed = _later(_entries, entry, flag) || changed);
    other._hashes.forEach((hash, flag) => changed = _later(_hashes, hash, flag) || changed);
    other._hashOf.forEach((entry, hash) => _hashOf.putIfAbsent(entry, () => hash));
    return changed;
  }

  void set(DrimeEntry entry, bool hidden, DateTime now) {
    final last = max(_entries[entry.id]?.at ?? 0, _hashes[entry.fileHash]?.at ?? 0);
    _add(entry.id, entry.fileHash, (hidden: hidden, at: _after(last, now)));
  }

  bool hidesHash(String hash) => _hashes[hash]?.hidden ?? false;

  /// A photo that Drime does not have yet. true: something changed.
  bool setHash(String hash, bool hidden, DateTime now) {
    if (hidesHash(hash) == hidden) {
      return false;
    }
    return _later(_hashes, hash, (hidden: hidden, at: _after(_hashes[hash]?.at, now)));
  }

  /// What no mark says: Drime did not have it when it was hidden or shown again, so there is no number to make a mark of.
  List<String> get _contents {
    final said = {
      for (final MapEntry(key: entry, value: hash) in _hashOf.entries)
        if ((_entries[entry]?.at ?? 0) >= (_hashes[hash]?.at ?? 0)) hash,
    };
    return _hashes.keys.toSet().difference(said).toList()..sort();
  }

  Map<String, dynamic> toJson() => {
    'version': 2,
    'entries': [
      for (final id in _entries.keys.toList()..sort())
        if (_entries[id]!.hidden) id,
    ],
    'hashes': [
      for (final hash in _hashes.keys.toList()..sort())
        if (_hashes[hash]!.hidden) hash,
    ],
    'marks': [
      for (final id in _entries.keys.toList()..sort())
        {'e': id, 's': ?_hashOf[id], 'h': _entries[id]!.hidden, 't': _entries[id]!.at},
    ],
    'contents': [
      for (final hash in _contents) {'s': hash, 'h': _hashes[hash]!.hidden, 't': _hashes[hash]!.at},
    ],
  };
}

/// The picture as the editor left it, a file of its own in Drime beside the original, so that the iPhone app and Drime's
/// website show it as well. This is noted before the file is sent, so that nobody ever takes it for a photo of its own.
class EditedFile {
  /// 0 until it is sent: then its [hash] tells which file it is
  final int entry;

  /// SHA-256; empty when the photo is the original again
  final String hash;

  /// The edit it was made with ([SavedEdit.key])
  final String key;

  /// Files of earlier edits, which go to Drime's trash
  final List<int> old;

  const EditedFile({this.entry = 0, this.hash = '', this.key = '', this.old = const []});

  static EditedFile? of(Object? json) => switch (json) {
    {'e': final num entry, 's': final String hash, 'k': final String key} => EditedFile(
      entry: entry.toInt(),
      hash: hash,
      key: key,
      old: [...?(json['o'] as List?)?.whereType<num>().map((id) => id.toInt())],
    ),
    _ => null,
  };

  Map<String, Object?> toJson() => {'e': entry, 's': hash, 'k': key, if (old.isNotEmpty) 'o': old};
}

/// What the person says about photos in this app: favourites, captions, dates, places, albums, stacks. A tree whose leaves
/// are `[value, time of the change]`. Two phones combine theirs leaf by leaf: the later change counts. Unknown leaves
/// of a newer version of the app are kept.
///
/// ```json
/// {"version": 1, "photos": {"<entry>": {"hash": "…", "favorite": [true, 1.5]}},
///  "albums": {"<id>": {"name": ["…", 1.5], "photos": {"<entry>": [true, 1.5]}}}}
/// ```
class DrimeNotes {
  static const file = 'fotos-android.json';

  final Map<String, dynamic> _tree;
  Map<String, List<String>>? _byHash;

  DrimeNotes([Map<String, dynamic>? json]) : _tree = json ?? {} {
    _tree['version'] = 1;
  }

  /// Also " (1)", which Drime may add to a name that is taken
  static bool isFile(String name) {
    final lower = name.toLowerCase();
    return lower == file || lower.startsWith('fotos-android (') && lower.endsWith(').json');
  }

  static bool _isLeaf(Object? value) => value is List && value.length == 2 && value.last is num;

  /// One of the copies is of a later version, which this app only reads.
  bool isReadOnly = false;

  bool merge(Map<String, dynamic> other) {
    isReadOnly = isReadOnly || (other['version'] is num && (other['version'] as num) > 1);
    final changed = _merge(_tree, other);
    _byHash = changed ? null : _byHash;
    return changed;
  }

  static bool _merge(Map<String, dynamic> into, Map<String, dynamic> from) {
    var changed = false;
    from.forEach((key, theirs) {
      final mine = into[key];
      if (theirs is Map<String, dynamic>) {
        if (mine == null) {
          into[key] = jsonDecode(jsonEncode(theirs));
          changed = true;
        } else if (mine is Map<String, dynamic>) {
          changed = _merge(mine, theirs) || changed;
        }
      } else if (_isLeaf(theirs)) {
        if (mine == null || _isLeaf(mine) && _isLater(theirs as List, mine as List)) {
          into[key] = theirs;
          changed = true;
        }
      } else if (mine == null) {
        into[key] = theirs;
        changed = true;
      }
    });
    return changed;
  }

  /// At the same time every phone has to come to the same result, whichever that is.
  static bool _isLater(List theirs, List mine) {
    final difference = (theirs.last as num).compareTo(mine.last as num);
    return difference > 0 || difference == 0 && jsonEncode(theirs.first).compareTo(jsonEncode(mine.first)) > 0;
  }

  Map<String, dynamic> _node(List<String> path) {
    var node = _tree;
    for (final part in path) {
      node = (node[part] ??= <String, dynamic>{}) as Map<String, dynamic>;
    }
    return node;
  }

  /// [last]: when something was said about it elsewhere, which this has to come after
  void _set(List<String> path, String key, Object? value, DateTime now, {double? last}) {
    final node = _node(path);
    final before = node[key];
    final own = _isLeaf(before) ? ((before as List).last as num).toDouble() : 0.0;
    node[key] = [value, _after(max(own, last ?? 0), now)];
  }

  static Object? _value(Map? node, String key) {
    final leaf = node?[key];
    return _isLeaf(leaf) ? (leaf as List).first : null;
  }

  Map<String, dynamic> get _photos => _node(const ['photos']);

  // Photos

  /// The notes of a file, and those of others with the same content: such files are one photo, and a file that was sent
  /// again has another number.
  Iterable<Map> _photo(DrimeEntry entry) {
    final own = _photos['${entry.id}'];
    if (entry.fileHash == null) {
      return [if (own is Map) own];
    }
    final byHash = _byHash ??= () {
      final found = <String, List<String>>{};
      for (final MapEntry(:key, :value) in _photos.entries) {
        if (value is Map && value['hash'] is String) {
          (found[value['hash'] as String] ??= []).add(key);
        }
      }
      return found;
    }();
    return [
      if (own is Map) own,
      for (final key in byHash[entry.fileHash] ?? const <String>[])
        if (key != '${entry.id}') _photos[key] as Map,
    ];
  }

  /// What was said last
  List? _leaf(DrimeEntry entry, String field) {
    List? last;
    for (final notes in _photo(entry)) {
      final leaf = notes[field];
      if (_isLeaf(leaf) && (last == null || _isLater(leaf as List, last))) {
        last = leaf as List;
      }
    }
    return last;
  }

  Object? photo(DrimeEntry entry, String field) => _leaf(entry, field)?.first;

  /// When that was said, on this phone or another one
  DateTime? timeOf(DrimeEntry entry, String field) => switch (_leaf(entry, field)) {
    [_, final num seconds] => DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round()),
    _ => null,
  };

  void setPhoto(DrimeEntry entry, String field, Object? value, DateTime now) {
    final path = ['photos', '${entry.id}'];
    if (_photos['${entry.id}'] == null) {
      // what was said about the same content under another entry goes on
      final before = _photo(entry).firstOrNull;
      if (before != null) {
        _photos['${entry.id}'] = jsonDecode(jsonEncode(before));
      }
    }
    _node(path)['hash'] ??= entry.fileHash;
    final last = (_leaf(entry, field)?.last as num?)?.toDouble();
    _byHash = null;
    _set(path, field, value, now, last: last);
  }

  /// The edited pictures that lie in Drime next to their originals
  List<({int photo, String? hash, EditedFile file})> get editedFiles => [
    for (final MapEntry(:key, :value) in _photos.entries)
      if (value is Map && int.tryParse(key) != null)
        if (EditedFile.of(_value(value, 'editedFile')) case final file?)
          (photo: int.parse(key), hash: value['hash'] as String?, file: file),
  ];

  // Albums and stacks: named sets of photos

  static const albums = 'albums';
  static const stacks = 'stacks';

  /// Those that were not deleted
  List<DrimeSet> sets(String kind) => [
    for (final MapEntry(:key, :value) in _node([kind]).entries)
      if (value is Map<String, dynamic> && _value(value, 'deleted') != true) DrimeSet._(key, value),
  ];

  DrimeSet? set(String kind, String id) {
    final node = _node([kind])[id];
    return node is Map<String, dynamic> && _value(node, 'deleted') != true ? DrimeSet._(id, node) : null;
  }

  /// Also one that was deleted since
  bool has(String kind, String id) => _node([kind])[id] != null;

  static String _newId() {
    final random = Random.secure();
    final hex = [for (var i = 0; i < 32; i++) random.nextInt(16).toRadixString(16)];
    hex[12] = '4';
    hex[16] = '89ab'[random.nextInt(4)];
    final digits = hex.join();
    return [
      digits.substring(0, 8),
      digits.substring(8, 12),
      digits.substring(12, 16),
      digits.substring(16, 20),
      digits.substring(20),
    ].join('-');
  }

  DrimeSet create(String kind, DateTime now, {String? id}) {
    id ??= _newId();
    _set([kind, id], 'created', now.millisecondsSinceEpoch, now);
    return DrimeSet._(id, _node([kind, id]));
  }

  void setField(String kind, String id, String field, Object? value, DateTime now) =>
      _set([kind, id], field, value, now);

  /// By [hash] the photo is known again when its file gets another number. For [last] see [_set].
  void setMember(String kind, String id, int entry, bool isIn, DateTime now, {String? hash, double? last}) {
    _set([kind, id, 'photos'], '$entry', isIn, now, last: last);
    if (hash != null) {
      _node([kind, id, DrimeSet._contents])['$entry'] ??= [hash, 0];
    }
  }

  /// Notes the content of those members of albums and stacks that only have a number yet. true: there were some
  bool learn(String? Function(int entry) hashOf) {
    if (isReadOnly) {
      return false;
    }
    var hasNews = false;
    for (final kind in const [albums, stacks]) {
      for (final set in sets(kind)) {
        final ids = {
          for (final said in set.said)
            if (said.isIn) said.entry,
          if (set['cover'] case final num cover) cover.toInt(),
        };
        for (final id in ids) {
          if (set.hashOf(id) == null) {
            if (hashOf(id) case final hash?) {
              _node([kind, set.id, DrimeSet._contents])['$id'] = [hash, 0];
              hasNews = true;
            }
          }
        }
      }
    }
    return hasNews;
  }

  bool get isEmpty => !_tree.values.any((value) => value is Map && value.isNotEmpty);

  Map<String, dynamic> toJson() => _tree;
}

class DrimeSet {
  final String id;
  final Map<String, dynamic> _node;

  const DrimeSet._(this.id, this._node);

  Object? operator [](String field) => DrimeNotes._value(_node, field);

  DateTime get created => DateTime.fromMillisecondsSinceEpoch((this['created'] as num? ?? 0).toInt(), isUtc: true);

  /// Time of the latest change to it or to what is in it
  DateTime get changed {
    var latest = 0.0;
    void look(Object? value) {
      if (DrimeNotes._isLeaf(value)) {
        latest = max(latest, ((value! as List).last as num).toDouble());
      } else if (value is Map) {
        value.values.forEach(look);
      }
    }

    look(_node);
    return DateTime.fromMicrosecondsSinceEpoch((latest * 1e6).round(), isUtc: true);
  }

  /// Which file is or was in it, and since when. Several of them can be the same photo: see `DrimeLibrary.membersOf`.
  List<DrimeSaid> get said => switch (_node['photos']) {
    final Map members => [
      for (final MapEntry(:key, value: leaf) in members.entries)
        if (int.tryParse('$key') case final entry? when DrimeNotes._isLeaf(leaf))
          (entry: entry, isIn: (leaf as List).first == true, at: (leaf.last as num).toDouble()),
    ],
    _ => const [],
  };

  static const _contents = 'contents';

  /// SHA-256 of the file that had this number
  String? hashOf(int entry) => switch (_node[_contents]) {
    final Map contents => DrimeNotes._value(contents, '$entry') as String?,
    _ => null,
  };
}

typedef DrimeSaid = ({int entry, bool isIn, double at});

/// A readable copy of a file the app keeps in Drime, with the time (seconds since 1970) it was written
typedef DrimeCopy = ({int id, Map<String, dynamic> json, double written});

/// A small file of the app in "Camera uploads". Several phones write it: each write is a read first.
class DrimeKeptFile {
  final DrimeApi api;
  final String name;
  final bool Function(String name) isFile;

  const DrimeKeptFile(this.api, this.name, this.isFile);

  /// Every copy among the [children] of the folder, newest first. `broken`: the newest one can't be read.
  Future<({List<DrimeCopy> copies, bool broken})> read(Iterable<DrimeEntry> children) async {
    final files = children.where((entry) => !entry.isFolder && isFile(entry.name)).toList()
      ..sort((a, b) {
        final order = _written(b).compareTo(_written(a));
        return order == 0 ? b.id.compareTo(a.id) : order;
      });
    final copies = <DrimeCopy>[];
    var broken = false;
    for (final (index, entry) in files.take(20).indexed) {
      final json = await load(api, entry);
      if (json == null) {
        broken = broken || index == 0;
      } else {
        copies.add((id: entry.id, json: json, written: _written(entry)));
      }
    }
    return (copies: copies, broken: broken);
  }

  static double _written(DrimeEntry entry) => (entry.lastModified?.millisecondsSinceEpoch ?? 0) / 1000;

  /// null: its content is gone, or is not what it should be
  static Future<Map<String, dynamic>?> load(DrimeApi api, DrimeEntry entry) async {
    try {
      final json = jsonDecode(await utf8.decodeStream(await api.download(entry.hash)));
      return json is Map<String, dynamic> ? json : null;
    } on DrimeException catch (error) {
      if (error.status == 404) {
        return null;
      }
      rethrow;
    } on FormatException {
      return null;
    }
  }

  /// Sends it as a new file. The copies it was made from go to Drime's trash only once Drime proves that it holds the new
  /// one. A copy that can't be read stays, and so does one that was written meanwhile.
  Future<void> write(Map<String, dynamic> json, DrimeEntry folder, List<DrimeCopy> replaced) async {
    final bytes = utf8.encode(jsonEncode(json));
    final hash = sha256.convert(bytes).toString();
    final file = File('${Directory.systemTemp.path}/fotos-${DrimeOAuth.random(9)}.json');
    try {
      await file.writeAsBytes(bytes, flush: true);
      final entry = await api.upload((
        file: file,
        name: name,
        size: bytes.length,
        mime: 'application/json',
        parentId: folder.id,
        sha256: hash,
        lastModified: DateTime.now(),
      ));
      if (!await api.verify(entry.id, hash)) {
        throw const DrimeException(0, 'Drime did not store the change. It is sent again later.');
      }
      await api.trash([
        for (final copy in replaced)
          if (copy.id != entry.id) copy.id,
      ]);
    } finally {
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }
}
