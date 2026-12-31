import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/smart/analysis_copy.dart';
import 'package:immich_mobile/drime/smart/people.dart';
import 'package:immich_mobile/drime/smart/pixels.dart';
import 'package:immich_mobile/drime/smart/smart_brain.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';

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
});

/// What the phone does for it
abstract interface class SmartPhone {
  Future<Pixels?> pixels(SmartSource source, int edge);
  Future<Uint8List?> jpeg(SmartSource source, int size, {List<double>? part});
  Future<({bool isCharging, bool isSaving, bool isHot})> state();

  /// The photos of this phone by the SHA-256 (base64) of their content
  Map<String, String> localIds();

  /// What All Photos shows from this phone alone, once each: nothing that is in Drime or hidden there. null: not known now.
  List<PhonePhoto>? onlyHere();

  /// The photos in Drime (as the app calls them) that are in a folder of this phone that is excluded from All Photos
  List<String> leftOut();
}

/// Looks at every open photo of the library once: all of them while the phone charges, else a few of the newest a day
/// (`VisionIndexer.swift`). Hidden ones are left alone.
class SmartIndex {
  static const _aDay = 200;
  static const _edge = 1920;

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
  ({int all, int done}) get progress {
    final done = store.done();
    final all = _open;
    final withFaces = mayFindPeople;
    return (all: all.length, done: all.where((item) => _isSame(done[item.entry.id], item, withFaces)).length);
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
    var isOver = false;
    var isFreeNow = await isFree();
    var asked = now();
    while (due.isNotEmpty && !_isClosed) {
      final item = due.removeLast();
      if (!localIds.containsKey(item.checksum)) {
        if (now().difference(asked) > const Duration(seconds: 30)) {
          isFreeNow = await isFree();
          asked = now();
        }
        if (!isFreeNow) {
          // later, on Wi-Fi; photos of this phone go on
          isOver = true;
          continue;
        }
      }
      if (!await _isGoodMoment()) {
        isOver = true;
        break;
      }
      try {
        if (!await _look(item, localIds[item.checksum])) {
          _failed.add(item.entry.id);
          continue;
        }
      } on DrimeException {
        isOver = true;
        break;
      } on IOException {
        isOver = true;
        break;
      }
      _unsent++;
      if (++count % _portion == 0) {
        await sortPeople();
        changed?.call();
        _send();
      }
    }
    if (count > 0 && !_isClosed) {
      await sortPeople();
      changed?.call();
    }
    if (_unsent >= 100 || (copy?.isDue ?? false)) {
      _send();
    }
    if (isOver && !_isClosed) {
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

  Future<bool> _isGoodMoment() async {
    final state = await phone.state();
    if (state.isSaving || state.isHot) {
      return false;
    }
    if (state.isCharging) {
      return true;
    }
    // on battery
    final today = now().toIso8601String().substring(0, 10);
    var used = 0;
    try {
      final json = jsonDecode(await _budget.readAsString()) as Map<String, dynamic>;
      used = json['day'] == today ? json['count'] as int : 0;
    } catch (_) {
      // none yet
    }
    if (used >= _aDay) {
      return false;
    }
    await _budget.writeAsString(jsonEncode({'day': today, 'count': used + 1}));
    return true;
  }

  Future<bool> _look(DrimeItem item, String? localId) async {
    final source = await sourceOf(item, localId);
    final picture = source == null ? null : await phone.pixels(source, _edge);
    final withFaces = mayFindPeople;
    final seen = picture == null ? null : await looker.look(picture, withFaces: withFaces);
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

  Future<void> sortPeople() async {
    if (!mayFindPeople) {
      return;
    }
    final open = {for (final item in _open) item.entry.id};
    final faces = store.faces().where((face) => open.contains(face.photo)).toList();
    final people = store.people();
    if (faces.isEmpty) {
      return;
    }
    final changes = await _sort(faces, people);
    if (mayFindPeople) {
      store.apply(changes, now());
    }
  }

  /// On its own, because an isolate gets everything around it as well
  static Future<PeopleChanges> _sort(List<KnownFace> faces, List<KnownPerson> people) =>
      Isolate.run(() => const PeopleSorter(newId: SmartStore.newId).sort(faces, people));

  /// The face that shows best who somebody is
  KnownFace? faceOf(String person) {
    final open = {for (final item in _open) item.entry.id};
    KnownFace? best;
    for (final face in store.faces(person: person, withVectors: false)) {
      if (open.contains(face.photo) && (best == null || face.show > best.show)) {
        best = face;
      }
    }
    return best;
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
