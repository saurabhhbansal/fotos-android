import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/smart/analysis_copy.dart';
import 'package:immich_mobile/drime/smart/people.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/drime/smart/pixels.dart';
import 'package:immich_mobile/drime/smart/smart_brain.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';
import 'package:logging/logging.dart';

/// Where to get a picture of a file: from this phone, a file of the app, as bytes, or a video at an address
typedef SmartSource = ({String? localId, bool isVideo, String? path, Uint8List? bytes, Uri? video});

/// A photo of this phone that is not in Drime
typedef PhonePhoto = ({
  String id,
  String checksum,
  String name,
  int size,
  bool isVideo,
  DateTime taken,
  double? latitude,
  double? longitude,
  String? folder,
  int? width,
  int? height,
  Duration? length,
  bool isFavorite,
  bool isLive,

  /// In a folder that is excluded from All Photos
  bool isExcluded,

  /// What its file says. null: not read yet, or no sense could be made of it
  ({String? make, String? model, String? lens, String? codec, bool isSpatial})? camera,
});

/// Whether it is a good moment. `isOpen`: the app is in front
typedef PhoneMoment = ({bool isCharging, bool isSaving, bool isHot, bool isOpen});

/// Why pictures wait to be looked at
enum SmartWait { saving, heat, charger, wifi, connection, restore }

/// How far it is. `perPicture`: how long one takes, if known
typedef SmartProgress = ({int all, int done, int failed, bool isWorking, SmartWait? wait, Duration? perPicture});

/// What the phone does for it
abstract interface class SmartPhone {
  Future<Pixels?> pixels(SmartSource source, int edge);
  Future<Uint8List?> jpeg(SmartSource source, int size, {List<double>? part});
  Future<PhoneMoment> state();

  /// The photos of this phone by the SHA-256 (base64) of their content
  Map<String, String> localIds();

  /// What All Photos shows from this phone alone, once each: nothing that is in Drime or hidden there. null: not known now.
  List<PhonePhoto>? onlyHere();

  /// The photos in Drime (as the app calls them) that are in a folder of this phone that is excluded from All Photos
  List<String> leftOut();
}

/// Looks at every open photo of the library once: all of them while the phone charges, else a few of the last weeks a day,
/// and only with the app open (`VisionIndexer.swift`). Hidden ones are left alone.
class SmartIndex {
  static const _aDay = 200;
  static const _recent = Duration(days: 30);

  /// People at the back of a group are a few dozen pixels across in it. The rest is read from a smaller copy.
  static const _edge = 2560;

  /// People are sorted after so many pictures, so that the first ones show up soon
  static const _portion = 300;
  static const _pause = Duration(minutes: 10);

  final SmartStore store;
  final SmartLooker looker;
  final SmartPhone phone;
  final DrimeApi api;
  final DrimeLibrary library;

  /// Whether data costs nothing
  final Future<bool> Function() isFree;

  /// The address of an original, for videos Drime has no picture of
  final Uri Function(int entry) original;
  final File _budget;
  final DateTime Function() now;

  /// Whether the app knows what is in Drime. Before that, a hidden photo would look like one that is only on the phone.
  final bool Function() isSettled;

  /// Originals are coming back to the phone, which has enough to do then
  final bool Function() isResting;

  /// The photos that are only on this phone, by their number in the [store]
  Map<int, ({DrimeItem item, PhonePhoto photo})> _onlyHere = const {};
  bool _isAsked = false;

  /// What is kept of it in Drime
  late final AnalysisCopy? copy;

  /// Pictures looked at since the last part was sent there
  int _unsent = 0;

  /// Told when there is something new to show
  void Function()? changed;

  Future<void>? _running;
  Timer? _again;
  bool _isClosed = false;
  final Set<int> _failed = {};
  bool _isWorking = false;
  SmartWait? _wait;
  SmartWait? _notedWait;
  Duration? _perPicture;
  static final _log = Logger('Smart');

  SmartIndex({
    required this.store,
    required this.looker,
    required this.phone,
    required this.api,
    required this.library,
    required this.isFree,
    required this.original,
    required Directory directory,
    this.now = DateTime.now,
    this.isSettled = _always,
    this.isResting = _never,
    AnalysisCopy Function(Iterable<DrimeItem> Function() photos)? copy,
  }) : _budget = File('${directory.path}/smart-day.json') {
    this.copy = copy?.call(() => library.items.where((item) => !item.isMotion).followedBy(phoneItems))
      ?..onRead = _showRead;
  }

  Future<void> _showRead() async {
    if (!_isClosed) {
      await sortPeople();
      changed?.call();
    }
  }

  static bool _always() => true;
  static bool _never() => false;

  Future<void> close() async {
    _isClosed = true;
    _again?.cancel();
    await _running;
    await looker.close();
    await copy?.close();
    store.close();
  }

  List<DrimeItem> get _open => [
    for (final item in library.items)
      if (!item.isTrashed && !item.isHidden && !item.isMotion) item,
    ...phoneItems,
  ];

  // Photos that are only on this phone

  static const _phonePrefix = 'phone:';

  /// They have the form of an item of Drime, with a number below zero.
  Iterable<DrimeItem> get phoneItems => _onlyHere.values.map((here) => here.item);

  DrimeItem? itemOf(int entry) => entry < 0 ? _onlyHere[entry]?.item : library.item(entry);

  PhonePhoto? photoOf(int entry) => _onlyHere[entry]?.photo;

  ({double latitude, double longitude})? placeOf(int entry) {
    final photo = photoOf(entry);
    final (latitude, longitude) = (photo?.latitude, photo?.longitude);
    return latitude == null || longitude == null || latitude == 0 && longitude == 0
        ? null
        : (latitude: latitude, longitude: longitude);
  }

  /// What the app calls such a photo: its content, as it finds it by that
  static String phoneId(String checksum) => '$_phonePrefix$checksum';

  static bool isPhoneId(String id) => id.startsWith(_phonePrefix);

  static String checksumOf(String phoneId) => phoneId.substring(_phonePrefix.length);

  int? phoneEntry(String id) => isPhoneId(id)
      ? _onlyHere.values.where((here) => phoneId(here.item.checksum) == id).firstOrNull?.item.entry.id
      : null;

  /// Looks which photos are only on this phone, and gives what is known of a photo to the number it has now: it was
  /// backed up, or uploaded again. Returns whether there are others than before.
  bool settle() {
    final before = {for (final here in _onlyHere.values) here.photo};
    if (_isClosed || !isSettled() || !library.isKnown) {
      _onlyHere = const {};
      return before.isNotEmpty;
    }
    final inDrime = {
      for (final item in library.items)
        if (!item.checksum.startsWith('drime:')) item.checksum: item.entry,
    };
    final looked = store.checksums();
    final moved = <int, ({int entry, int size})>{};
    void move(int from, String checksum) {
      final entry = inDrime[checksum];
      if (entry != null && entry.id != from) {
        moved[from] = (entry: entry.id, size: entry.size);
      }
    }

    looked.forEach((entry, checksum) {
      if (entry > 0 &&
          checksum != null &&
          library.item(entry)?.entry.id != entry &&
          !looked.containsKey(inDrime[checksum]?.id)) {
        move(entry, checksum);
      }
    });
    final numbers = store.phonePhotos();
    numbers.forEach((checksum, entry) => move(entry, checksum));
    if (moved.isNotEmpty) {
      store.move(moved);
    }
    store.setChecksums({
      for (final MapEntry(key: checksum, value: entry) in inDrime.entries)
        if (looked.containsKey(entry.id) && looked[entry.id] != checksum) entry.id: checksum,
    });

    final photos = phone.onlyHere() ?? [for (final here in _onlyHere.values) here.photo];
    final open = [
      for (final photo in photos)
        if (!inDrime.containsKey(photo.checksum)) photo,
    ];
    final known = open.every((photo) => numbers.containsKey(photo.checksum))
        ? numbers
        : store.addPhonePhotos(open.map((photo) => photo.checksum));
    _onlyHere = {
      for (final photo in open)
        known[photo.checksum]!: (
          photo: photo,
          item: DrimeItem(
            entry: DrimeEntry(
              id: known[photo.checksum]!,
              name: photo.name,
              type: photo.isVideo ? 'video' : 'image',
              hash: '',
              size: photo.size,
              capturedAt: photo.taken,
            ),
            folder: null,
            isVideo: photo.isVideo,
            isMotion: false,
            motionId: null,
            isHidden: false,
            isTrashed: false,
            checksum: photo.checksum,
          ),
        ),
    };
    final after = open.toSet();
    return after.length != before.length || !after.containsAll(before);
  }

  /// What was seen on photos that left the phone and are not in Drime
  void _forgetGone(Map<String, String> localIds) {
    if (localIds.isEmpty || !isSettled() || !library.isKnown) {
      return;
    }
    final gone = [
      for (final MapEntry(key: checksum, value: entry) in store.phonePhotos().entries)
        if (!localIds.containsKey(checksum) && !_onlyHere.containsKey(entry)) entry,
    ];
    if (gone.isNotEmpty) {
      store.forgetPhonePhotos(gone);
    }
  }

  /// Of the photos that are looked at: how many there are, and how many are done
  SmartProgress get progress {
    final done = store.done();
    final all = _open;
    final withFaces = mayFindPeople;
    return (
      all: all.length,
      done: all.where((item) => _isSame(done[item.entry.id], item, withFaces)).length,
      failed: all.where((item) => _failed.contains(item.entry.id)).length,
      isWorking: _isWorking,
      wait: _wait,
      perPicture: _perPicture,
    );
  }

  bool get isOn => store.isOn;

  /// Turned off, nothing new is looked at. What is known stays.
  void choose({bool? isOn, bool? isOnlyCharging}) {
    if (isOn != null) {
      store.isOn = isOn;
    }
    if (isOnlyCharging != null) {
      store.isOnlyCharging = isOnlyCharging;
    }
    unawaited(run());
  }

  /// Those that could not be read have another try.
  void retryFailed() {
    _failed.clear();
    unawaited(run());
  }

  bool get mayFindPeople => store.mayFindPeople ?? false;

  /// The person's answer. Without a yes, people who are known stay as they are and nothing new is looked at.
  Future<void> allowPeople(bool isAllowed, {bool isKept = false}) async {
    store.setMayFindPeople(isAllowed);
    await copy?.keepPeople(isAllowed && isKept);
    unawaited(run());
  }

  /// Everything about people, here and in Drime (there as soon as it can be reached)
  Future<void> erasePeople() async {
    await allowPeople(false);
    store.forgetPeople();
    await copy?.erasePeople();
  }

  /// The content of a photo on the phone is its number, so its size says nothing more.
  static bool _isSame(({int size, int edge, bool withFaces})? done, DrimeItem item, bool withFaces) =>
      done != null &&
      done.edge > 0 &&
      (item.entry.id < 0 || done.size == item.entry.size) &&
      (done.withFaces || !withFaces);

  /// Goes on until there is nothing left to do, or it is no good moment.
  Future<void> run() {
    _isAsked = true;
    return _running ??= _runAll().whenComplete(() => _running = null);
  }

  Future<void> _runAll() async {
    // photos that came meanwhile have their turn too
    while (_isAsked && !_isClosed) {
      _isAsked = false;
      if (settle()) {
        changed?.call();
      }
      await _run();
      _isWorking = false;
    }
  }

  Future<void> _run() async {
    _again?.cancel();
    if (_isClosed) {
      return;
    }
    if (copy case final copy?) {
      await copy.finishErasing();
      if (await copy.readIfDue()) {
        await _showRead();
      }
      if (_isClosed) {
        return;
      }
    }
    final done = store.done();
    final present = {for (final item in library.items) item.entry.id};
    final gone = done.keys.where((entry) => entry > 0 && !present.contains(entry)).toList();
    // an empty library is one that was not read yet
    if (gone.isNotEmpty && present.isNotEmpty) {
      store.forget(gone);
    }
    final localIds = phone.localIds();
    _forgetGone(localIds);
    _wait = null;
    if (!isOn) {
      return;
    }
    final withFaces = mayFindPeople;
    final due = [
      for (final item in _open)
        if (!_failed.contains(item.entry.id))
          if (done[item.entry.id] case final before
              when !_isSame(before, item, withFaces) ||
                  // seen only as a small picture, and now the photo itself is here
                  before!.edge < 1000 && localIds.containsKey(item.checksum))
            item,
    ]..sort((a, b) => a.taken.compareTo(b.taken));
    var count = 0;
    SmartWait? wait;
    var isFreeNow = await isFree();
    var asked = now();
    final watch = Stopwatch();
    while (due.isNotEmpty && !_isClosed && isOn) {
      final item = due.removeLast();
      final isHere = localIds.containsKey(item.checksum);
      if (!isHere) {
        if (now().difference(asked) > const Duration(seconds: 30)) {
          isFreeNow = await isFree();
          asked = now();
        }
        // later, on Wi-Fi; photos of this phone go on
        if (!isFreeNow || wait == SmartWait.connection) {
          wait ??= SmartWait.wifi;
          continue;
        }
      }
      if (await _whyNot(item) case final why?) {
        wait = why;
        break;
      }
      _isWorking = true;
      watch
        ..reset()
        ..start();
      try {
        if (!await _look(item, localIds[item.checksum])) {
          _failed.add(item.entry.id);
          continue;
        }
      } on DrimeException {
        wait = SmartWait.connection;
        continue;
      } on IOException {
        wait = SmartWait.connection;
        continue;
      }
      final before = _perPicture;
      _perPicture = before == null ? watch.elapsed : (before * 9 + watch.elapsed) ~/ 10;
      _unsent++;
      if (++count % _portion == 0) {
        await sortPeople();
        changed?.call();
        _send();
      }
    }
    final isAnew = wait == null && due.isEmpty && (store.sortedWith ?? PeopleSorter.model) != PeopleSorter.model;
    if ((count > 0 || isAnew) && !_isClosed) {
      await sortPeople(isAnew: isAnew);
      changed?.call();
    }
    if (!_isClosed && (isAnew || store.sortedWith == null)) {
      store.sortedWith = PeopleSorter.model;
    }
    _wait = wait;
    if (count > 0 || wait != _notedWait) {
      _notedWait = wait;
      _log.info('Looked at $count, ${_failed.length} failed so far, waits for ${wait?.name ?? 'nothing'}');
    }
    if (_unsent >= 100 || (copy?.isDue ?? false)) {
      _send();
    }
    if (wait != null && !_isClosed) {
      _again = Timer(_pause, () => unawaited(run()));
    }
  }

  /// Nothing waits for it: a slow connection would hold up everything.
  void _send() {
    final had = _unsent;
    unawaited(
      copy?.write().then((isSent) {
        if (isSent) {
          _unsent -= had;
        }
      }),
    );
  }

  /// Why this one has to wait; null: it is a good moment.
  Future<SmartWait?> _whyNot(DrimeItem item) async {
    if (isResting()) {
      return SmartWait.restore;
    }
    final state = await phone.state();
    if (state.isSaving) {
      return SmartWait.saving;
    }
    if (state.isHot) {
      return SmartWait.heat;
    }
    if (state.isCharging) {
      return null;
    }
    // on battery
    if (store.isOnlyCharging || !state.isOpen || now().difference(item.taken) > _recent) {
      return SmartWait.charger;
    }
    final today = now().toIso8601String().substring(0, 10);
    var used = 0;
    try {
      final json = jsonDecode(await _budget.readAsString()) as Map<String, dynamic>;
      used = json['day'] == today ? json['count'] as int : 0;
    } catch (_) {
      // none yet
    }
    if (used >= _aDay) {
      return SmartWait.charger;
    }
    await _budget.writeAsString(jsonEncode({'day': today, 'count': used + 1}));
    return null;
  }

  Future<bool> _look(DrimeItem item, String? localId) async {
    final source = await sourceOf(item, localId);
    final picture = source == null ? null : await phone.pixels(source, _edge);
    final withFaces = mayFindPeople;
    final known = [
      if (withFaces)
        for (final face in store.faces(entry: item.entry.id, withVectors: false))
          if (face.isPlaced) face.seen,
    ];
    final seen = picture == null ? null : await looker.look(picture, withFaces: withFaces, known: known);
    if (seen == null || _isClosed) {
      return false;
    }
    final edge = picture!.width > picture.height ? picture.width : picture.height;
    // nothing larger is to be had of a photo on this phone
    store.put(
      item.entry.id,
      item.entry.size,
      localId != null && edge < _edge ? _edge : edge,
      seen,
      checksum: item.checksum.startsWith('drime:') ? null : item.checksum,
      // (it may have been taken back meanwhile)
      withFaces: withFaces && mayFindPeople,
      hasCode: picture.hasCode,
    );
    return true;
  }

  /// The best picture that is at hand: large ones are never loaded from Drime for this.
  Future<SmartSource?> sourceOf(DrimeItem item, String? localId) async {
    if (localId != null) {
      return (localId: localId, isVideo: item.isVideo, path: null, bytes: null, video: null);
    }
    final path = item.entry.thumbnail;
    if (path != null) {
      Future<Uint8List> load(String path) async {
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in (await api.thumbnail(path)).timeout(const Duration(seconds: 30))) {
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      }

      Uint8List? bytes;
      try {
        bytes = await load(path);
      } on DrimeException catch (error) {
        if (error.status != 403 && error.status != 404 && error.status != 410) {
          rethrow;
        }
        final fresh = (await library.renewed(item.entry.id)).thumbnail;
        bytes = fresh == null ? null : await load(fresh);
      }
      if (bytes != null) {
        return (localId: null, isVideo: false, path: null, bytes: bytes, video: null);
      }
    }
    return item.isVideo
        ? (localId: null, isVideo: true, path: null, bytes: null, video: original(item.entry.id))
        : null;
  }

  // People

  /// [isAnew]: groups without a name are formed again. What somebody did by hand stays.
  Future<void> sortPeople({bool isAnew = false}) async {
    if (!mayFindPeople) {
      return;
    }
    final open = {for (final item in _open) item.entry.id};
    final faces = store.faces();
    final closed = {for (final face in faces) face.photo}.difference(open);
    if (faces.every((face) => closed.contains(face.photo))) {
      return;
    }
    final changes = await _sort(faces, store.people(), closed, isAnew);
    if (mayFindPeople) {
      store.apply(changes, now());
    }
  }

  /// On its own, because an isolate gets everything around it as well
  static Future<PeopleChanges> _sort(List<KnownFace> faces, List<KnownPerson> people, Set<int> closed, bool isAnew) =>
      Isolate.run(
        () => const PeopleSorter(newId: SmartStore.newId).sort(faces, people, closed: closed, isAnew: isAnew),
      );

  /// The faces on photos that are shown
  List<KnownFace> openFaces() {
    final open = {for (final item in _open) item.entry.id};
    return [
      for (final face in store.faces())
        if (open.contains(face.photo)) face,
    ];
  }

  /// The face on the photo that somebody chose, else the one that shows best who it is. Never one on a hidden photo.
  KnownFace? faceOf(String person) {
    final open = {for (final item in _open) item.entry.id};
    final cover = store.people().where((other) => other.id == person).firstOrNull?.cover;
    KnownFace? best;
    for (final face in store.faces(person: person, withVectors: false)) {
      if (!open.contains(face.photo)) {
        continue;
      }
      if (face.photo == cover) {
        return face;
      }
      if (best == null || face.show > best.show) {
        best = face;
      }
    }
    return best;
  }

  Future<List<PersonMatch>> review(String person) => _review(person, openFaces(), store.people());

  static Future<List<PersonMatch>> _review(String person, List<KnownFace> faces, List<KnownPerson> people) =>
      Isolate.run(() => PeopleMore.review(person, faces, people));

  /// Others who may be the same, most alike first
  Future<List<String>> alike(String person) => _alike(person, openFaces());

  static Future<List<String>> _alike(String person, List<KnownFace> faces) =>
      Isolate.run(() => [for (final other in PeopleMore.alike(person, faces)) other.person]);

  /// Groups somebody made, then those the app suggests
  List<PeopleGroup> groups() {
    final people = store.people();
    final open = {
      for (final person in people)
        if (!person.isHidden) person.id,
    };
    final (:made, :removed) = store.groups();
    final known = {...removed, for (final group in made) PeopleMore.key(group.people)};
    final together = made.isEmpty && open.length < 2
        ? const <List<String>>[]
        : PeopleMore.together(openFaces(), people);
    return [
      for (final group in made)
        if (group.people.every(open.contains)) group,
      for (final people in together)
        if (!known.contains(PeopleMore.key(people))) (id: PeopleMore.key(people), people: people, name: null),
    ];
  }

  Future<Uint8List?> portrait(KnownFace face) async {
    final item = itemOf(face.photo);
    if (item == null) {
      return null;
    }
    final source = await sourceOf(item, phone.localIds()[item.checksum]);
    // some room around the face; the picture may be higher than wide, so both sides are taken on their own
    final (mx, my) = (face.width * 0.45, face.height * 0.35);
    return source == null
        ? null
        : phone.jpeg(
            source,
            300,
            part: [face.x - mx, face.y - my, face.x + face.width + mx, face.y + face.height + my],
          );
  }
}
