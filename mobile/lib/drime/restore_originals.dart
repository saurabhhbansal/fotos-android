import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/drime_library.dart';

/// A file in Drime. `sha256` is null when Drime was sent none.
typedef RestoreItem = ({String id, String name, String device, int size, DateTime taken, String? sha256});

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

  /// Writes the original to [file].
  Future<void> download(String id, File file);

  /// Into the phone's photos. Returns its ID there.
  Future<String?> save(File file, String name, DateTime taken);

  /// The original of this item is back: its small copy goes, unless it was edited since.
  Future<void> dropSmallCopy(String id);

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

  /// A photo is on the phone twice for a moment: the file from Drime, and what goes into the photos.
  static bool fits(int size, {required int free, required int onTheWay, required int keepGB}) =>
      free - 2 * onTheWay - 2 * size >= keepGB * gigabyte;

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

typedef RestoreOverview = ({
  String own,
  Map<String, String> names,
  int hidden,
  Map<String, ({int count, int bytes})> devices,
});

/// "Restore Originals": brings back what is only in Drime, for somebody who stops using the app or changes phones.
///
/// - Nothing is deleted, neither in Drime nor on the phone.
/// - A photo counts once the file from Drime had the right bytes, Android took it, and hands out the same bytes.
/// - Hidden photos stay in Drime: on the phone every app could see them.
/// - It goes on while the app is open; what is left to do is looked up anew each time, so it can stop at any moment.
class RestoreOriginals {
  static const _parallel = 3;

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
    final devices = <String, ({int count, int bytes})>{if (own.isNotEmpty) own: (count: 0, bytes: 0)};
    for (final item in RestoreRules.missing(items, await _place.onPhone())) {
      // back already, only not read by the app so far
      if (_state.saved[item.id] case final id? when await _place.has(id)) {
        continue;
      }
      final before = devices[item.device] ?? (count: 0, bytes: 0);
      devices[item.device] = (count: before.count + 1, bytes: before.bytes + item.size);
    }
    return (own: own, names: names, hidden: hidden, devices: devices);
  }

  Future<void> start(Set<String> devices) {
    _set(_state.copyWith(isActive: true, isPaused: false, devices: devices, done: 0, doneBytes: 0));
    return kick();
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
    _set(_state.copyWith(isActive: false, isPaused: false));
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
    if (!_state.isActive || _state.isPaused || _isStopping) {
      return Future.value();
    }
    return _run ??= _work().whenComplete(() {
      _run = null;
      _isRunning = false;
      changed?.call();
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
    if (_parts.existsSync()) {
      await _parts.delete(recursive: true);
    }
    await _parts.create(recursive: true);

    final List<RestoreItem> items;
    try {
      items = (await _place.inDrime()).items;
    } catch (_) {
      waitsFor = RestoreWait.connection;
      return;
    }
    final list = <RestoreItem>[];
    final saved = <String, String>{};
    for (final item in RestoreRules.missing(items, await _place.onPhone())) {
      if (_state.saved[item.id] case final id? when await _place.has(id)) {
        saved[item.id] = id;
      } else if (_state.devices.contains(item.device)) {
        list.add(item);
      }
    }
    _set(_state.copyWith(saved: saved));
    left = list.length;
    leftBytes = list.fold(0, (sum, item) => sum + item.size);
    tooLarge = failed = 0;
    changed?.call();

    var next = 0;
    var onTheWay = 0;
    var failedInRow = 0;
    var checked = DateTime.now();
    Future<void> worker() async {
      while (next < list.length && !_isStopping && waitsFor == null) {
        final item = list[next++];
        // one that is too large does not hold up the smaller ones behind it
        if (!RestoreRules.fits(item.size, free: await _place.freeSpace(), onTheWay: onTheWay, keepGB: _state.keepGB)) {
          tooLarge++;
          continue;
        }
        onTheWay += item.size;
        final isBack = await _restore(item).onError((_, _) => false);
        onTheWay -= item.size;
        if (isBack) {
          failedInRow = 0;
          left--;
          leftBytes -= item.size;
          _set(_state.copyWith(done: _state.done + 1, doneBytes: _state.doneBytes + item.size), isStep: true);
        } else {
          failed++;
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
      _set(_state.copyWith(isActive: false, finished: DateTime.now()));
    }
  }

  /// true: it is on the phone, and its bytes are those Drime has.
  Future<bool> _restore(RestoreItem item) async {
    final file = File('${_parts.path}/${item.id}');
    try {
      final expected = item.sha256 == null ? null : DrimeItem.toBase64(item.sha256!);
      if (expected != null && await _isThere(item, expected)) {
        return true;
      }
      await _place.download(item.id, file);
      final hash = base64Encode((await sha256.bind(file.openRead()).first).bytes);
      if (await file.length() != item.size || expected != null && hash != expected) {
        return false;
      }
      if (expected == null && await _isThere(item, hash)) {
        return true;
      }
      final id = await _place.save(file, item.name, item.taken);
      if (id == null) {
        return false;
      }
      _state = _state.copyWith(unproven: {..._state.unproven, item.id: id});
      if (await _place.hash(id) != hash) {
        return false;
      }
      return await _count(item, id);
    } finally {
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }

  /// On the phone after all: from an earlier try, or only not read by the app so far
  Future<bool> _isThere(RestoreItem item, String hash) async {
    for (final id in {?_state.unproven[item.id], ...await _place.unread(item.name)}) {
      if (await _place.hash(id) == hash) {
        return _count(item, id);
      }
    }
    return false;
  }

  Future<bool> _count(RestoreItem item, String id) async {
    // whatever comes next: not a second time
    _state = _state.copyWith(saved: {..._state.saved, item.id: id}, unproven: {..._state.unproven}..remove(item.id));
    await _place.dropSmallCopy(item.id);
    return true;
  }
}
