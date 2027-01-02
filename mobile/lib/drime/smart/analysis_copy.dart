import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/smart/analysis_parts.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';
import 'package:sqlite3/sqlite3.dart';

typedef _File = ({DrimeEntry entry, String device, int part});

typedef _Job = ({
  String store,
  int version,
  bool withPeople,
  Map<String, String> known,
  String? people,
  String device,
  int part,

  /// The next part holds everything, together with what these parts of this device say
  bool isFull,
  List<Uint8List> before,
});

/// `changed`: SHA-256 → what to note once it is sent. `read`: which of the parts before could be understood
typedef _Made = ({Uint8List bytes, Map<String, String> changed, String? people, List<String> shas, List<int> read});

/// Keeps what this phone saw on the photos, and who is on them, in Drime, and reads what is there: from before the app was
/// installed again, and from other devices (`VisionSync` in `VisionIndexer.swift`; `AnalysisParts`).
///
/// This phone writes only parts of its own. People are in them only if somebody said yes to that.
class AnalysisCopy {
  static const _aDay = Duration(days: 1);

  final SmartStore store;
  final DrimeApi api;

  /// The app's folder in the workspace of the library (`SharedAlbums.folderIn`)
  final Future<DrimeEntry?> Function({required bool create}) folder;

  /// The ID of this device; null: not known, so nothing is written
  final Future<String?> Function() device;
  final Future<bool> Function() isFree;

  /// Every photo that may be looked at here, also a hidden one
  final Iterable<DrimeItem> Function() photos;
  final DateTime Function() now;
  final Duration handPause;
  final File _state;
  final File _sentFile;
  final File _readFile;

  /// Told when something was read while it was about to write
  Future<void> Function()? onRead;

  bool _isKept = false;

  /// Both were allowed: finding people, and keeping them in Drime
  bool get _keepsPeople => _isKept && (store.mayFindPeople ?? false);

  bool _isErasing = false;
  bool _hasPeople = false;
  bool _hasOlder = false;

  /// People are wanted since the parts were read: all of them are read again, before anything is written.
  bool _isUnread = false;
  DateTime? _read;
  DateTime? _written;
  Timer? _soon;
  Future<void>? _working;
  bool _isClosed = false;

  /// Something was changed by hand that was not sent yet
  bool _isAsked = false;

  AnalysisCopy({
    required this.store,
    required this.api,
    required this.folder,
    required this.device,
    required this.isFree,
    required this.photos,
    required Directory directory,
    required int account,
    this.now = DateTime.now,
    this.handPause = const Duration(seconds: 45),
  }) : _state = File('${directory.path}/analysis-copy-$account.json'),
       _sentFile = File('${directory.path}/analysis-sent-$account.json'),
       _readFile = File('${directory.path}/analysis-read-$account.json') {
    if (_json(_state) case final json?) {
      DateTime? time(String key) => switch (json[key]) {
        final int millis => DateTime.fromMillisecondsSinceEpoch(millis),
        _ => null,
      };
      _isKept = json['people'] == true;
      _isErasing = json['erasing'] == true;
      _hasPeople = json['hasPeople'] == true;
      _hasOlder = json['hasOlder'] == true;
      _isUnread = json['unread'] == true;
      _read = time('read');
      _written = time('written');
    }
    store.changedByHand = writeSoon;
  }

  static Map<String, dynamic>? _json(File file) {
    try {
      final json = jsonDecode(file.readAsStringSync());
      return json is Map<String, dynamic> ? json : null;
    } on Exception {
      return null;
    }
  }

  static Future<void> _write(File file, Object? json) async {
    final partial = File('${file.path}.new');
    await partial.writeAsString(jsonEncode(json), flush: true);
    await partial.rename(file.path);
  }

  Future<void> _save() => _write(_state, {
    'people': _isKept,
    'erasing': _isErasing,
    'hasPeople': _hasPeople,
    'hasOlder': _hasOlder,
    'unread': _isUnread,
    'read': _read?.millisecondsSinceEpoch,
    'written': _written?.millisecondsSinceEpoch,
  });

  Future<void> close() async {
    _isClosed = true;
    _soon?.cancel();
    store.changedByHand = null;
    await _working;
  }

  // People in Drime: off until somebody says yes

  /// `kept`: people are written to Drime. `erasing`: what is there is still to be deleted. `there`: Drime has some, as far
  /// as this phone knows. `older`: so may the file of an older iPhone version, which only an iPhone can take them out of.
  ({bool kept, bool erasing, bool there, bool older}) get people =>
      (kept: _isKept, erasing: _isErasing, there: _hasPeople, older: _hasOlder);

  Future<void> keepPeople(bool isKept) async {
    _isKept = isKept;
    if (isKept) {
      // another device, or this one before it was set up again, may have left people there that were not taken over
      _isUnread = true;
    }
    await _save();
    if (isKept) {
      writeSoon();
    }
  }

  /// Takes people out of everything in Drime, for good. What could not be done now is tried again with the next run.
  Future<void> erasePeople() async {
    _isErasing = true;
    await _save();
    await finishErasing();
  }

  Future<void> finishErasing() async {
    if (_isErasing) {
      await _alone(_erase);
    }
  }

  // One after the other, and nothing of it stops anything else

  Future<bool> _alone(Future<bool> Function() work) async {
    while (_working != null) {
      await _working;
    }
    if (_isClosed) {
      return false;
    }
    final done = Completer<void>();
    _working = done.future;
    try {
      return await work();
    } on DrimeException {
      return false;
    } on IOException {
      return false;
    } on TimeoutException {
      return false;
    } on SqliteException {
      return false;
    } finally {
      _working = null;
      done.complete();
    }
  }

  /// After a change by hand: once the person is done with it
  void writeSoon() {
    _isAsked = true;
    _soon?.cancel();
    if (!_isClosed) {
      _soon = Timer(handPause, () => unawaited(write()));
    }
  }

  Future<List<_File>> _files(DrimeEntry home) async {
    final files = <_File>[];
    var hasOlder = false;
    for (final entry in await api.children(home)) {
      if (entry.isFolder) {
        continue;
      }
      if (AnalysisParts.parse(entry.name) case (:final device, :final part)) {
        files.add((entry: entry, device: device, part: part));
      }
      hasOlder = hasOlder || AnalysisParts.isOlder(entry.name);
    }
    _hasOlder = hasOlder;
    return files;
  }

  /// null: Drime has no content for it any more. Everything else that goes wrong is thrown: a part that can't be loaded
  /// now is not an empty one.
  Future<Uint8List?> _load(DrimeEntry entry) async {
    try {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in (await api.download(entry.hash)).timeout(const Duration(minutes: 1))) {
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    } on DrimeException catch (error) {
      if (error.status == 404) {
        return null;
      }
      rethrow;
    }
  }

  // Reading

  /// About once a day: takes over what this phone has not found out itself. true: there is something new
  Future<bool> readIfDue() async {
    final last = _read;
    if (!_isUnread && last != null && now().difference(last).abs() < _aDay || !await isFree()) {
      return false;
    }
    return _alone(() async {
      final isAgain = _isUnread;
      _isUnread = false;
      var isDone = false;
      try {
        final isNew = await _readAll(isAgain: isAgain);
        isDone = !_isClosed;
        return isNew;
      } finally {
        _isUnread = _isUnread || isAgain && !isDone;
      }
    });
  }

  Future<bool> _readAll({required bool isAgain}) async {
    final withPeople = _keepsPeople;
    final home = await folder(create: false);
    final files = home == null ? const <_File>[] : await _files(home);
    final mine = await device();
    final here = <String, DrimeItem>{
      for (final item in photos())
        if (!item.checksum.startsWith('drime:')) AnalysisParts.toHex(item.checksum): item,
    };
    final done = store.done();
    final wanted = {
      for (final MapEntry(key: sha, value: item) in here.entries)
        if (done[item.entry.id] == null) ReadParts.short(sha),
    };
    final read = switch (isAgain ? null : _json(_readFile)) {
      final json? => ReadParts.fromJson(json),
      null => ReadParts(),
    }..keepOnly(files.map((file) => file.entry.id));
    // The first one to know a photo counts: this phone's own parts (after a reinstall), then those of the others, the
    // newest first.
    int rank(_File file) => file.device == mine ? 0 : 1;
    final sorted = [...files]
      ..sort((a, b) {
        for (final order in [
          rank(a).compareTo(rank(b)),
          a.device.compareTo(b.device),
          b.part.compareTo(a.part),
          b.entry.id.compareTo(a.entry.id),
        ]) {
          if (order != 0) {
            return order;
          }
        }
        return 0;
      });
    var isNew = false;
    final over = <String>{};
    final lists = <String, List<Object?>>{};
    // of each device the parts that were read before, newest first
    final passed = <String, List<_File>>{};
    for (final file in sorted) {
      if (over.contains(file.device)) {
        // a newer one holds it all
        read.done(file.entry.id, const []);
        continue;
      }
      if (!read.isDue(file.entry.id, wanted)) {
        (passed[file.device] ??= []).add(file);
        continue;
      }
      final bytes = await _load(file.entry);
      if (_isClosed) {
        return isNew;
      }
      if (bytes == null) {
        continue;
      }
      final part = await Isolate.run(() => AnalysisParts.unpack(bytes));
      if (part == null) {
        // not understood: it stays where it is
        read.done(file.entry.id, const []);
        continue;
      }
      _hasPeople = _hasPeople || AnalysisParts.hasPeople(part);
      if (part['base'] == true) {
        over.add(file.device);
      }
      // every list of people is whole: only the newest one of a device, also where its part was read before
      List<Object?>? people;
      if (withPeople) {
        if (part['people'] case final List list) {
          people = lists[file.device] ??= await _newestPeople(passed[file.device] ?? const []) ?? list.cast();
        }
      }
      isNew = await _adopt(part, here, people) || isNew;
      read.done(file.entry.id, {
        for (final key in ['items', 'faces', 'clip']) ...?(part[key] as Map?)?.keys.cast<String>(),
      });
    }
    await _write(_readFile, read.toJson());
    _read = now();
    await _save();
    return isNew;
  }

  /// The list of people of the first of [files] that has one; null: none does
  Future<List<Object?>?> _newestPeople(List<_File> files) async {
    for (final file in files) {
      final bytes = await _load(file.entry);
      if (bytes == null) {
        continue;
      }
      final part = await Isolate.run(() => AnalysisParts.unpack(bytes));
      if (part?['people'] case final List list) {
        return list.cast();
      }
    }
    return null;
  }

  /// [people]: the list of its device; null: nothing about people is taken over
  Future<bool> _adopt(Map<String, dynamic> part, Map<String, DrimeItem> here, List<Object?>? people) async {
    final items = (part['items'] as Map).cast<String, Object?>();
    final faces = (part['faces'] as Map?)?.cast<String, Object?>() ?? const {};
    final pictures = (part['clip'] as Map?)?.cast<String, Object?>() ?? const {};
    // other models see other things: of those only who is on a photo is taken over
    final isAlike = part['clipModel'] == AnalysisParts.clipModel;
    if (people != null) {
      final used = <String>{
        if (isAlike)
          for (final MapEntry(key: sha, value: list) in faces.entries)
            if (here.containsKey(sha) && list is List)
              for (final face in list)
                if (face is Map && face['p'] is String) face['p'] as String,
      };
      store.adoptPeople(people, used, now());
    }
    var isNew = people?.isNotEmpty ?? false;
    final known = here.entries.where((photo) => items.containsKey(photo.key) || faces.containsKey(photo.key)).toList();
    for (var start = 0; start < known.length; start += 200) {
      if (_isClosed) {
        break;
      }
      store.together(() {
        for (final MapEntry(key: sha, value: photo) in known.skip(start).take(200)) {
          final item = items[sha];
          final on = switch (faces[sha]) {
            final List list => list.cast<Object?>(),
            _ => const <Object?>[],
          };
          final vector = isAlike ? AnalysisParts.unpackPicture(pictures[sha]) : null;
          if (item is Map<String, dynamic> && vector != null && item['version'] == SmartStore.version) {
            if (store.adoptPicture(
              photo.entry.id,
              photo.entry.size,
              photo.checksum,
              item,
              vector,
              people == null ? null : on,
            )) {
              isNew = true;
              continue;
            }
          }
          if (people != null && on.isNotEmpty) {
            store.tellFaces(photo.entry.id, photo.checksum, on);
            isNew = true;
          }
        }
      });
      // the app's calls have their turn
      await Future<void>.delayed(Duration.zero);
    }
    return isNew;
  }

  // Writing

  /// Whether a few photos are worth another part: the last one is old, or somebody changed something by hand
  bool get isDue =>
      _isAsked ||
      switch (_written) {
        final last? => now().difference(last).abs() >= _aDay,
        null => true,
      };

  /// Sends what was found since the last time, as a part of its own. false: not now
  Future<bool> write() async {
    if (!await isFree()) {
      return false;
    }
    // first what was asked for before
    await finishErasing();
    // (what is there after a reinstall is known before it is put together)
    if (await readIfDue() && !_isClosed) {
      await onRead?.call();
    }
    return !_isErasing && await _alone(_writePart);
  }

  Future<bool> _writePart() async {
    final device = await this.device();
    if (device == null || _isUnread) {
      return false;
    }
    final home = await folder(create: true);
    if (home == null) {
      return false;
    }
    final own = (await _files(home)).where((file) => file.device == device).toList()
      ..sort((a, b) => a.part == b.part ? a.entry.id.compareTo(b.entry.id) : a.part.compareTo(b.part));
    final sent = switch (_json(_sentFile)) {
      final json? => SentParts.fromJson(json),
      null => null,
    };
    final isFull = SentParts.isFull(sent, device, own.map((file) => file.entry.id).toSet());
    final loaded = <DrimeEntry>[];
    final before = <Uint8List>[];
    if (isFull) {
      for (final file in own) {
        if (await _load(file.entry) case final bytes?) {
          loaded.add(file.entry);
          before.add(bytes);
        }
      }
    }
    final known = isFull ? const <String, String>{} : sent!.items;
    final last = [if (sent?.device == device) sent!.part, ...own.map((file) => file.part)];
    final part = last.fold(0, (top, part) => part > top ? part : top) + 1;
    final withPeople = _keepsPeople;
    _isAsked = false;
    final made = await _makeAside((
      store: store.path,
      version: SmartStore.version,
      withPeople: withPeople,
      known: known,
      people: isFull ? null : sent?.people,
      device: device,
      part: part,
      isFull: isFull,
      before: before,
    ));
    if (made == null) {
      return true;
    }
    // what was said meanwhile counts
    if (_isClosed || _isErasing || _isUnread || withPeople != _keepsPeople) {
      return false;
    }
    final entry = await _upload(home, AnalysisParts.name(device, part), made.bytes);
    await _write(
      _sentFile,
      SentParts(
        device: device,
        part: part,
        count: isFull ? 1 : sent!.count + 1,
        entries: [if (!isFull) ...sent!.entries, entry.id],
        items: {...known, ...made.changed},
        people: made.people ?? (isFull ? null : sent!.people),
      ).toJson(),
    );
    // nothing to read in what comes from here
    final read = switch (_json(_readFile)) {
      final json? => ReadParts.fromJson(json),
      null => ReadParts(),
    }..done(entry.id, made.shas);
    await _write(_readFile, read.toJson());
    _written = now();
    _hasPeople = _hasPeople || withPeople;
    await _save();
    // Only now, and only what the new one holds. If it fails, the next one with everything does it.
    await api.trash([
      for (final index in made.read)
        if (loaded[index].id != entry.id) loaded[index].id,
    ]);
    return true;
  }

  Future<DrimeEntry> _upload(DrimeEntry home, String name, Uint8List bytes) async {
    final hash = sha256.convert(bytes).toString();
    final file = File('${Directory.systemTemp.path}/fotos-${DrimeOAuth.random(9)}.deflate');
    try {
      await file.writeAsBytes(bytes, flush: true);
      final entry = await api.upload((
        file: file,
        name: name,
        size: bytes.length,
        mime: 'application/octet-stream',
        parentId: home.id,
        sha256: hash,
        lastModified: now(),
      ));
      if (!await api.verify(entry.id, hash)) {
        throw const DrimeException(0, 'Drime did not store the change. It is sent again later.');
      }
      return entry;
    } finally {
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }

  /// On its own, because an isolate gets everything around it as well
  static Future<_Made?> _makeAside(_Job job) => Isolate.run(() => _make(job));

  /// null: there is nothing new to say
  static _Made? _make(_Job job) {
    String digest(Object? json) => base64Encode(sha256.convert(utf8.encode(jsonEncode(json))).bytes.sublist(0, 9));
    final items = <String, Object?>{};
    final faces = <String, Object?>{};
    final clip = <String, Object?>{};
    final changed = <String, String>{};
    List<Object?>? people;
    String? peopleSaid;
    final db = sqlite3.open(job.store, mode: OpenMode.readOnly);
    try {
      db.execute('PRAGMA busy_timeout = 10000');
      final facesOf = <int, List<Map<String, Object?>>>{};
      if (job.withPeople) {
        for (final row in db.select('SELECT * FROM face ORDER BY id')) {
          final not = (jsonDecode(row['not_people'] as String) as List).cast<String>();
          (facesOf[row['entry'] as int] ??= []).add({
            'x': row['x'],
            'y': row['y'],
            'w': row['width'],
            'h': row['height'],
            'q': row['quality'],
            if (row['vector'] case final Uint8List vector) ...{'v': base64Encode(vector), 'k': AnalysisParts.faceModel},
            'p': ?row['person'],
            if (row['manual'] == 1) 'm': true,
            if (not.isNotEmpty) 'r': not,
          });
        }
        people = [
          for (final row in db.select('SELECT * FROM person ORDER BY id'))
            {
              'id': row['id'],
              'name': row['name'],
              'hidden': row['hidden'] == 1,
              'favorite': row['favorite'] == 1,
              'birthDate': ?row['birth_date'],
              'created': AnalysisParts.toApple(DateTime.fromMillisecondsSinceEpoch(row['created'] as int, isUtc: true)),
            },
        ];
        peopleSaid = digest(people);
      }
      final pictures = db.prepare(
        'SELECT entry, edge, vector, text, boxes, checksum FROM picture '
        'WHERE version = ? AND edge > 0 AND checksum IS NOT NULL AND vector IS NOT NULL ORDER BY entry DESC',
      );
      final cursor = pictures.selectCursor([job.version]);
      while (cursor.moveNext()) {
        final row = cursor.current;
        final sha = AnalysisParts.toHex(row['checksum'] as String);
        if (items.containsKey(sha) || changed.containsKey(sha)) {
          continue;
        }
        final on = facesOf[row['entry']] ?? const [];
        final item = {
          'labels': const <String, Object?>{},
          'text': row['text'],
          'categories': const <Object?>[],
          'faces': 0,
          'version': job.version,
          // only this app reads these: where the lines of text are, and how large the picture was
          'boxes': jsonDecode(row['boxes'] as String),
          'edge': row['edge'],
        };
        final picture = AnalysisParts.packPicture(Int8List.sublistView(row['vector'] as Uint8List));
        final before = (job.known[sha] ?? ':').split(':');
        final seen = digest([item, picture]);
        final who = job.withPeople ? digest(on) : before.last;
        if (before.first == seen && before.last == who) {
          continue;
        }
        changed[sha] = '$seen:$who';
        items[sha] = {...item, 'faces': on.length};
        clip[sha] = picture;
        if (on.isNotEmpty) {
          faces[sha] = on;
        }
      }
      pictures.close();
    } finally {
      db.close();
    }
    final hasNewPeople = job.isFull ? people?.isNotEmpty ?? false : peopleSaid != null && peopleSaid != job.people;
    if (changed.isEmpty && !hasNewPeople && !(job.isFull && job.before.isNotEmpty)) {
      return null;
    }
    var part = <String, dynamic>{
      'items': items,
      'clip': clip,
      if (job.withPeople) ...{'faces': faces, 'people': people},
    };
    // Together with what only the parts know (photos that are gone from here). One that can't be understood stays.
    final read = <int>[];
    if (job.isFull) {
      Map<String, dynamic>? sum;
      for (final (index, bytes) in job.before.indexed) {
        final next = AnalysisParts.unpack(bytes);
        if (next == null) {
          continue;
        }
        read.add(index);
        if (sum == null || next['base'] == true) {
          sum = next;
        } else {
          AnalysisParts.add(sum, next);
        }
      }
      if (sum != null) {
        // (fields a later version wrote stay)
        AnalysisParts.add(sum, part);
        part = sum;
      }
    }
    part.addAll({
      'version': 2,
      'device': job.device,
      'part': job.part,
      'base': job.isFull,
      'finds': ['text', if (part['people'] != null) 'faces'],
      'clipModel': AnalysisParts.clipModel,
    });
    return (
      bytes: Uint8List.fromList(AnalysisParts.pack(part)),
      changed: changed,
      people: peopleSaid,
      shas: (part['items'] as Map).keys.cast<String>().toList(),
      read: read,
    );
  }

  // Deleting people

  Future<bool> _erase() async {
    final home = await folder(create: false);
    if (home != null) {
      final gone = <int>{};
      for (final file in await _files(home)) {
        final bytes = await _load(file.entry);
        // a broken one holds nothing to keep
        final clean = bytes == null
            ? null
            : await Isolate.run(() {
                final part = AnalysisParts.unpack(bytes);
                if (part == null) {
                  return (isClean: false, bytes: null);
                }
                final without = AnalysisParts.withoutPeople(part);
                return (isClean: without == null, bytes: without == null ? null : AnalysisParts.pack(without));
              });
        if (clean?.isClean ?? false) {
          continue;
        }
        if (clean?.bytes case final bytes?) {
          await _upload(home, AnalysisParts.name(file.device, file.part), Uint8List.fromList(bytes));
        }
        await api.trash([file.entry.id]);
        gone.add(file.entry.id);
      }
      // also what was replaced earlier
      final trashed = [
        for (final entry in (await api.trashed()).values)
          if (!entry.isFolder &&
              (AnalysisParts.parse(entry.name) != null || AnalysisParts.isOlder(entry.name)) &&
              (gone.contains(entry.id) || entry.parentId == home.id))
            entry,
      ];
      if (trashed.isNotEmpty) {
        await api.erase(trashed);
      }
    }
    _isErasing = false;
    _hasPeople = false;
    await _save();
    return true;
  }
}
