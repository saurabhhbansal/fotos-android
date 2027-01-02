import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:logging/logging.dart';

/// The video of a Live Photo, which lies in Drime as a file of its own
typedef RestoreMotion = ({String id, String name, int size, String? sha256});

/// A file in Drime. `sha256` is null when Drime was sent none. `isEdited`: it was edited in the app. `album`: the folder
/// it lies in below that of its device, if any. `motion`: it is a Live Photo, and one item with its video
typedef RestoreItem = ({
  String id,
  String name,
  String device,
  int size,
  DateTime taken,
  String? sha256,
  bool isEdited,
  String? album,
  RestoreMotion? motion,
});

extension on RestoreItem {
  /// Of all its files
  int get bytes => size + (motion?.size ?? 0);

  /// The video, brought like a file of its own into the same place
  RestoreItem file(RestoreMotion motion) => (
    id: motion.id,
    name: motion.name,
    device: device,
    size: motion.size,
    taken: taken,
    sha256: motion.sha256,
    isEdited: false,
    album: album,
    motion: null,
  );
}

/// What waits for something else before the restore goes on
enum RestoreWait { charger, wifi, connection, permission }

/// The phone and Drime, as far as a restore needs them
abstract interface class RestorePlace {
  /// Everything in Drime but hidden photos and the trash. `own`: the folder of this phone, empty while it has none.
  /// `names`: those of the devices whose folders these are
  Future<({String own, Map<String, String> names, int hidden, List<RestoreItem> items})> inDrime();

  /// SHA-256 (as the app keeps it, in base64) of the photos on this phone
  Future<Set<String>> onPhone();

  /// Photos of this phone with this name whose content was not read yet
  Future<List<String>> unread(String name);

  Future<String?> hash(String localId);

  /// The items whose original this app took off the phone
  Future<Set<String>> originalsTaken();

  /// Writes the original to [file]. With [resume] it goes on after what is in the file already.
  Future<void> download(String id, File file, {required bool resume});

  /// Into the phone's photos, in the folder it came from. Returns its ID there.
  Future<String?> save(File file, RestoreItem item);

  /// The original of [item] is on the phone again, as the photo [localId]: its small copy goes, unless it was edited
  /// since, and the edit made in the app is put beside it. [checksum]: of the original, as the app keeps it
  Future<void> cameBack(RestoreItem item, String localId, String checksum);

  /// Is this photo still there?
  Future<bool> has(String localId);
  Future<int> freeSpace();
  Future<bool> isCharging();
  Future<bool> isUnmetered();
  Future<bool> isReachable();
  Future<bool> mayRead();
}

/// What a restore has to remember to go on where it was. Which originals are still missing is not kept: the phone itself
/// says so.
class RestoreState {
  final bool isActive;
  final bool isPaused;

  /// Folders in "Camera uploads" whose photos come back
  final Set<String> devices;

  /// Whether the photos this app took off the phone come back
  final bool withFreed;

  /// The items that could not be brought back in the last run that got to the end
  final Set<String> problems;
  final int done;
  final int doneBytes;
  final int keepGB;
  final bool wifiOnly;
  final bool chargingOnly;
  final DateTime? finished;

  /// Brought back, but the app has not read them yet: item → photo on this phone
  final Map<String, String> saved;

  /// Taken by Android, but its bytes were not seen to be right: item → photo on this phone. It is looked at again before
  /// the item comes a second time.
  final Map<String, String> unproven;

  const RestoreState({
    this.isActive = false,
    this.isPaused = false,
    this.devices = const {},
    this.withFreed = true,
    this.problems = const {},
    this.done = 0,
    this.doneBytes = 0,
    this.keepGB = 10,
    this.wifiOnly = true,
    this.chargingOnly = false,
    this.finished,
    this.saved = const {},
    this.unproven = const {},
  });

  RestoreState copyWith({
    bool? isActive,
    bool? isPaused,
    Set<String>? devices,
    bool? withFreed,
    Set<String>? problems,
    int? done,
    int? doneBytes,
    int? keepGB,
    bool? wifiOnly,
    bool? chargingOnly,
    DateTime? finished,
    Map<String, String>? saved,
    Map<String, String>? unproven,
  }) => RestoreState(
    isActive: isActive ?? this.isActive,
    isPaused: isPaused ?? this.isPaused,
    devices: devices ?? this.devices,
    withFreed: withFreed ?? this.withFreed,
    problems: problems ?? this.problems,
    done: done ?? this.done,
    doneBytes: doneBytes ?? this.doneBytes,
    keepGB: keepGB ?? this.keepGB,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    chargingOnly: chargingOnly ?? this.chargingOnly,
    finished: finished ?? this.finished,
    saved: saved ?? this.saved,
    unproven: unproven ?? this.unproven,
  );

  factory RestoreState.fromJson(Map<String, dynamic> json) => RestoreState(
    isActive: json['active'] == true,
    isPaused: json['paused'] == true,
    devices: {...?(json['devices'] as List?)?.cast<String>()},
    withFreed: json['freed'] != false,
    problems: {...?(json['problems'] as List?)?.cast<String>()},
    done: json['done'] as int? ?? 0,
    doneBytes: json['doneBytes'] as int? ?? 0,
    keepGB: max(RestoreRules.keepChoices.first, json['keepGB'] as int? ?? 10),
    wifiOnly: json['wifiOnly'] != false,
    chargingOnly: json['chargingOnly'] == true,
    finished: DateTime.tryParse('${json['finished']}'),
    saved: {...?(json['saved'] as Map?)?.cast<String, String>()},
    unproven: {...?(json['unproven'] as Map?)?.cast<String, String>()},
  );

  Map<String, Object?> toJson() => {
    'active': isActive,
    'paused': isPaused,
    'devices': devices.toList(),
    'freed': withFreed,
    'problems': problems.toList(),
    'done': done,
    'doneBytes': doneBytes,
    'keepGB': keepGB,
    'wifiOnly': wifiOnly,
    'chargingOnly': chargingOnly,
    'finished': finished?.toIso8601String(),
    'saved': saved,
    'unproven': unproven,
  };
}

abstract final class RestoreRules {
  static const gigabyte = 1000000000;

  /// Space to leave free, in GB: the first is the least there is
  static const keepChoices = [5, 10, 20, 50];

  /// What "Download" leaves free
  static const downloadMargin = gigabyte ~/ 2;

  /// A file of this size goes on after an interruption, instead of starting again
  static const resumeFrom = 64 * 1000 * 1000;

  /// A photo is on the phone twice for a moment: the file from Drime, and what goes into the photos.
  static bool fits(int size, {required int free, required int onTheWay, required int keepGB}) =>
      free - 2 * onTheWay - 2 * size >= keepGB * gigabyte;

  /// The same for photos that somebody asks for one by one
  static bool fitsDownload(int size, {required int free}) => free - 2 * size >= downloadMargin;

  /// What is not on this phone, newest first; the same content only once
  static List<RestoreItem> missing(Iterable<RestoreItem> items, Set<String> onPhone) {
    final seen = <String>{};
    return [
      for (final item in items.toList()..sort((a, b) => b.taken.compareTo(a.taken)))
        if (item.sha256 case final hash
            when hash == null || !onPhone.contains(DrimeItem.toBase64(hash)) && seen.add(hash))
          item,
    ];
  }
}

typedef RestoreAmount = ({int count, int bytes});

/// What is to bring back. `freed`: the photos this app took off the phone. `devices`: everything else, by the folder of
/// the device: deleted on the phone by hand, or taken on another one. `knowsFreed`: whether anything is known of what
/// left this phone (nothing after the app was installed again). `problems`: how many of the last run are still missing
typedef RestoreOverview = ({
  String own,
  Map<String, String> names,
  int hidden,
  RestoreAmount freed,
  Map<String, RestoreAmount> devices,
  bool knowsFreed,
  int problems,
});

/// [saved] are on the phone now. `isShort`: nothing was loaded, as it doesn't all fit.
typedef BringResult = ({int saved, int failed, bool isShort});

/// "Restore Originals": brings back what is only in Drime, for somebody who stops using the app or changes phones.
///
/// - Nothing is deleted, neither in Drime nor on the phone.
/// - What this app took off the phone comes back unless somebody says no. What was deleted by hand or is from another
///   device comes only if its folder is chosen.
/// - A photo counts once the file from Drime had the right bytes, Android took it, and hands out the same bytes.
/// - Hidden photos stay in Drime: on the phone every app could see them.
/// - It goes on while the app is open; what is left to do is looked up anew each time, so it can stop at any moment.
class RestoreOriginals {
  /// Whether the restore whose state is in [file] is not finished, without opening it (which would go on with it).
  static bool isActiveIn(File file) {
    try {
      return RestoreState.fromJson(jsonDecode(file.readAsStringSync()) as Map<String, dynamic>).isActive;
    } on Exception {
      return false;
    }
  }

  static const _parallel = 3;
  static final _log = Logger('Restore');

  /// How it stood when last noted
  String _noted = '';

  final RestorePlace _place;
  final File _file;
  final Directory _parts;

  /// Told after every change
  void Function()? changed;

  RestoreState _state = const RestoreState();
  bool _isRunning = false;
  bool _isStopping = false;
  Timer? _again;
  Future<void>? _run;

  /// Single photos are being brought back ([bring]); the restore waits for them
  Future<void>? _bringing;

  /// This run
  int left = 0;
  int leftBytes = 0;

  /// So many don't fit, with the space that is to stay free
  int tooLarge = 0;
  int failed = 0;
  RestoreWait? waitsFor;

  RestoreOriginals(this._place, {required this._file, required this._parts}) {
    try {
      _state = RestoreState.fromJson(jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {
      // none so far
    }
  }

  RestoreState get state => _state;
  bool get isRunning => _isRunning;

  /// Photos are coming in now: the phone is busy with that, and nothing leaves it
  bool get isBusy => _isRunning && waitsFor == null;

  /// It runs, or goes on by itself once the charger, Wi-Fi or Drime is there
  bool get goesOn => _state.isActive && !_state.isPaused && (_isRunning || tooLarge == 0);

  DateTime _written = DateTime.fromMillisecondsSinceEpoch(0);

  /// [isStep]: one of thousands, which need not all be written
  void _set(RestoreState state, {bool isStep = false}) {
    _state = state;
    if (isStep && DateTime.now().difference(_written) < const Duration(seconds: 3)) {
      changed?.call();
      return;
    }
    _written = DateTime.now();
    final partial = File('${_file.path}.new')..writeAsStringSync(jsonEncode(state.toJson()), flush: true);
    partial.renameSync(_file.path);
    changed?.call();
  }

  Future<RestoreOverview> overview() async {
    final (:own, :names, :hidden, :items) = await _place.inDrime();
    final taken = await _place.originalsTaken();
    var freed = (count: 0, bytes: 0);
    var problems = 0;
    final devices = <String, RestoreAmount>{if (own.isNotEmpty) own: (count: 0, bytes: 0)};
    for (final item in RestoreRules.missing(items, await _place.onPhone())) {
      // back already, only not read by the app so far
      if (_state.saved[item.id] case final id? when await _place.has(id)) {
        continue;
      }
      if (_state.problems.contains(item.id)) {
        problems++;
      }
      if (taken.contains(item.id)) {
        freed = (count: freed.count + 1, bytes: freed.bytes + item.bytes);
      } else {
        final before = devices[item.device] ?? (count: 0, bytes: 0);
        devices[item.device] = (count: before.count + 1, bytes: before.bytes + item.bytes);
      }
    }
    return (
      own: own,
      names: names,
      hidden: hidden,
      freed: freed,
      devices: devices,
      knowsFreed: taken.isNotEmpty,
      problems: problems,
    );
  }

  Future<void> start(Set<String> devices, {bool withFreed = true}) {
    _set(
      _state.copyWith(
        isActive: true,
        isPaused: false,
        devices: devices,
        withFreed: withFreed,
        problems: const {},
        done: 0,
        doneBytes: 0,
      ),
    );
    return kick();
  }

  /// The same choice once more, for what failed
  Future<void> retry() => start(_state.devices, withFreed: _state.withFreed);

  /// Brings back just these items, as "Download" asks for, whatever the restore is set to. A restore under way waits.
  Future<BringResult> bring(
    Set<String> ids, {
    void Function(int done, int total)? progress,
    bool Function()? isCancelled,
  }) async {
    final before = _bringing;
    final done = Completer<void>();
    _bringing = done.future;
    try {
      await before;
      await stop();
      await _parts.create(recursive: true);
      final items = (await _place.inDrime()).items.where((item) => ids.contains(item.id)).toList();
      final size = items.fold(0, (sum, item) => sum + item.bytes);
      if (!RestoreRules.fitsDownload(size, free: await _place.freeSpace())) {
        return (saved: 0, failed: 0, isShort: true);
      }
      final onPhone = await _place.onPhone();
      var saved = 0;
      var failed = ids.length - items.length;
      for (final item in items) {
        if (isCancelled?.call() ?? false) {
          break;
        }
        await _tryRestore(item, onPhone) ? saved++ : failed++;
        progress?.call(saved + failed, ids.length);
      }
      _set(_state);
      return (saved: saved, failed: failed, isShort: false);
    } finally {
      done.complete();
      if (identical(_bringing, done.future)) {
        _bringing = null;
        unawaited(kick());
      }
    }
  }

  Future<void> pause() async {
    _set(_state.copyWith(isPaused: true));
    await stop();
  }

  Future<void> resume() {
    _set(_state.copyWith(isPaused: false));
    return kick();
  }

  /// For good. What is back stays.
  Future<void> end() async {
    await stop();
    await _removeParts();
    _set(_state.copyWith(isActive: false, isPaused: false));
  }

  /// Removes what is left of interrupted downloads, but that of [keep] items.
  Future<void> _removeParts({Set<String> keep = const {}}) async {
    if (!_parts.existsSync()) {
      return;
    }
    await for (final part in _parts.list()) {
      if (!keep.contains(part.uri.pathSegments.last)) {
        await part.delete(recursive: true);
      }
    }
  }

  Future<void> options({int? keepGB, bool? wifiOnly, bool? chargingOnly}) {
    _set(_state.copyWith(keepGB: keepGB, wifiOnly: wifiOnly, chargingOnly: chargingOnly));
    return kick();
  }

  /// Ends what is running, after the photos that are on their way.
  Future<void> stop() async {
    _isStopping = true;
    _again?.cancel();
    await _run;
    _isStopping = false;
  }

  Future<RestoreWait?> _wait() async {
    if (!await _place.mayRead()) {
      return RestoreWait.permission;
    }
    if (_state.chargingOnly && !await _place.isCharging()) {
      return RestoreWait.charger;
    }
    if (_state.wifiOnly && !await _place.isUnmetered()) {
      return RestoreWait.wifi;
    }
    return null;
  }

  /// Goes on if there is something to go on with.
  Future<void> kick() {
    if (!_state.isActive || _state.isPaused || _isStopping || _bringing != null) {
      return Future.value();
    }
    return _run ??= _work().whenComplete(() {
      _run = null;
      _isRunning = false;
      changed?.call();
      _note();
      // Wi-Fi, the charger or Drime can come back
      if (_state.isActive && !_state.isPaused && !_isStopping && tooLarge == 0) {
        _again?.cancel();
        _again = Timer(const Duration(seconds: 20), () => unawaited(kick()));
      }
    });
  }

  Future<void> _work() async {
    waitsFor = await _wait();
    if (waitsFor != null) {
      return;
    }
    _isRunning = true;
    changed?.call();
    await _parts.create(recursive: true);

    final List<RestoreItem> items;
    final Set<String> taken;
    try {
      items = (await _place.inDrime()).items;
      taken = await _place.originalsTaken();
    } catch (_) {
      waitsFor = RestoreWait.connection;
      return;
    }
    final list = <RestoreItem>[];
    final saved = <String, String>{};
    final onPhone = await _place.onPhone();
    for (final item in RestoreRules.missing(items, onPhone)) {
      if (_state.saved[item.id] case final id? when await _place.has(id)) {
        saved[item.id] = id;
      } else if (taken.contains(item.id) ? _state.withFreed : _state.devices.contains(item.device)) {
        list.add(item);
      }
    }
    await _removeParts(
      keep: {
        for (final item in list)
          if (item.size >= RestoreRules.resumeFrom) item.id,
      },
    );
    _set(_state.copyWith(saved: saved));
    left = list.length;
    leftBytes = list.fold(0, (sum, item) => sum + item.bytes);
    tooLarge = failed = 0;
    changed?.call();

    final problems = <String>{};
    var next = 0;
    var onTheWay = 0;
    var failedInRow = 0;
    var checked = DateTime.now();
    Future<void> worker() async {
      while (next < list.length && !_isStopping && waitsFor == null) {
        final item = list[next++];
        // one that is too large does not hold up the smaller ones behind it
        if (!RestoreRules.fits(item.bytes, free: await _place.freeSpace(), onTheWay: onTheWay, keepGB: _state.keepGB)) {
          tooLarge++;
          continue;
        }
        onTheWay += item.bytes;
        final isBack = await _tryRestore(item, onPhone);
        onTheWay -= item.bytes;
        if (isBack) {
          failedInRow = 0;
          left--;
          leftBytes -= item.bytes;
          _set(_state.copyWith(done: _state.done + 1, doneBytes: _state.doneBytes + item.bytes), isStep: true);
        } else {
          failed++;
          problems.add(item.id);
          // several in a row: is it them, or is Drime out of reach?
          if (++failedInRow % 5 == 0 && !await _place.isReachable()) {
            waitsFor ??= RestoreWait.connection;
          }
        }
        if (DateTime.now().difference(checked) > const Duration(seconds: 5)) {
          checked = DateTime.now();
          waitsFor ??= await _wait();
        }
      }
    }

    await Future.wait([for (var i = 0; i < _parallel; i++) worker()]);
    _set(_state);
    if (_isStopping || waitsFor != null) {
      return;
    }
    if (failed > 0 && !await _place.isReachable()) {
      waitsFor = RestoreWait.connection;
      return;
    }
    if (tooLarge == 0) {
      _set(_state.copyWith(isActive: false, finished: DateTime.now(), problems: problems));
      await _removeParts();
    }
  }

  void _note() {
    final now =
        '${_state.done} back, $failed failed, $left to go, waits for ${waitsFor?.name ?? 'nothing'}'
        '${tooLarge > 0 ? ', $tooLarge too large' : ''}';
    // it tries again every few seconds while it waits
    if (now != _noted) {
      _noted = now;
      _log.info(now);
    }
  }

  Future<bool> _tryRestore(RestoreItem item, Set<String> onPhone) => _restore(item, onPhone).onError((error, stack) {
    _log.warning('A file did not come back: ${errorKind(error!)}', null, stack);
    return false;
  });

  /// true: all its files are on the phone. [onPhone]: the checksums of what was there before
  Future<bool> _restore(RestoreItem item, Set<String> onPhone) async {
    // The video first: a photo that is on the phone counts as back, so it must not get there without its motion.
    if (item.motion case final motion?) {
      final hash = motion.sha256;
      final isThere = hash != null && onPhone.contains(DrimeItem.toBase64(hash));
      if (!isThere && !await _restoreFile(item.file(motion))) {
        return false;
      }
    }
    return _restoreFile(item);
  }

  /// true: it is on the phone, and its bytes are those Drime has.
  Future<bool> _restoreFile(RestoreItem item) async {
    final file = File('${_parts.path}/${item.id}');
    final isLarge = item.size >= RestoreRules.resumeFrom;
    var isHalf = false;
    try {
      final expected = item.sha256 == null ? null : DrimeItem.toBase64(item.sha256!);
      if (expected != null && await _isThere(item, expected)) {
        return true;
      }
      // from here, what arrived of a large file is kept for the next try
      isHalf = isLarge;
      // One that arrived whole before the app ended is not asked for again: there is no rest of it to send.
      if (!isLarge || !file.existsSync() || await file.length() < item.size) {
        await _place.download(item.id, file, resume: isLarge);
      }
      final length = await file.length();
      isHalf = isLarge && length < item.size;
      final hash = base64Encode((await sha256.bind(file.openRead()).first).bytes);
      if (length != item.size || expected != null && hash != expected) {
        return false;
      }
      if (expected == null && await _isThere(item, hash)) {
        return true;
      }
      final id = await _place.save(file, item);
      if (id == null) {
        return false;
      }
      _state = _state.copyWith(unproven: {..._state.unproven, item.id: id});
      if (await _place.hash(id) != hash) {
        return false;
      }
      return await _count(item, id, hash);
    } finally {
      if (!isHalf && file.existsSync()) {
        await file.delete();
      }
    }
  }

  /// On the phone after all: from an earlier try, or only not read by the app so far
  Future<bool> _isThere(RestoreItem item, String hash) async {
    for (final id in {?_state.unproven[item.id], ...await _place.unread(item.name)}) {
      if (await _place.hash(id) == hash) {
        return _count(item, id, hash);
      }
    }
    return false;
  }

  Future<bool> _count(RestoreItem item, String id, String hash) async {
    // whatever comes next: not a second time
    _state = _state.copyWith(saved: {..._state.saved, item.id: id}, unproven: {..._state.unproven}..remove(item.id));
    await _place.cameBack(item, id, hash);
    return true;
  }
}
