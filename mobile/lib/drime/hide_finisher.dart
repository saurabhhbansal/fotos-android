import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/drime/drime_api.dart';

/// Why a hidden photo is still on this phone
enum HideTrouble { notTried, refused, offline, wifi, upload, unconfirmed, copy, picture }

/// The phone and Drime, as far as [HideFinisher] needs them
abstract interface class HidePlace {
  Future<bool> isReachable();

  /// Files of hidden photos on this phone → their item in Drime (null while it has none), also those that another device hid
  Future<Map<String, String?>> files();

  /// Hidden items with a small copy on this phone
  Future<Set<String>> copies();

  /// Takes files off this phone that Drime confirms now. Returns which of them it confirmed: one of those that is still
  /// here was not given up by Android or the person. `unpictured`: no picture of them could be kept in the app, so they
  /// stay. [uploaded]: file → the item it was just sent as. Throws a [DrimeException] if Drime can't be asked.
  Future<({Set<String> confirmed, Set<String> unpictured})> remove(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
  });

  /// Sends the files that Drime does not have, or did not confirm once more. Returns those sent, with their item. [wait]: those that wait for
  /// Wi-Fi, as the settings of the backup say; null when somebody asked for it.
  Future<Map<String, String>> send(Map<String, String?> files, {Set<String>? wait});

  /// Takes small copies off this phone. Returns those that stay.
  Future<Set<String>> removeCopies(Set<String> remoteIds);

  /// Brings back what Hide took off this phone, of photos that are shown again. How many are still to come
  Future<int> putBack();
}

/// Hidden photos that are still on this phone, where every app can see them: just hidden, because Drime could not confirm
/// its copy, somebody said no, the app ended in between, or another device hid them. They are tried again, and the locked folder says
/// how many there are and why.
///
/// - A file goes only after Drime confirmed the same bytes. When it has no such copy, it gets the file once more before.
/// - By itself it is tried at most every ten minutes, what failed after six hours, and after a no not before somebody opens
///   the locked folder. "Try Again" tries all of them at once.
class HideFinisher {
  static const pause = Duration(minutes: 10);
  static const pauseAfterFailure = Duration(hours: 6);

  final HidePlace _place;
  final File _file;
  final DateTime Function() _now;

  /// Told after every change
  void Function()? changed;

  /// File of this phone, or item in Drime for a small copy → why it is still here, and since when
  Map<String, ({HideTrouble trouble, DateTime at})> _why = {};
  DateTime? _last;
  bool _isRefused = false;
  Set<String> _waiting = const {};
  Future<void>? _run;
  Future<int>? _back;

  HideFinisher(this._place, {required this._file, this._now = DateTime.now}) {
    try {
      final json = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
      _last = DateTime.tryParse('${json['last']}');
      _isRefused = json['refused'] == true;
      _why = {
        for (final MapEntry(:key, :value) in (json['why'] as Map<String, dynamic>).entries)
          if (HideTrouble.values.asNameMap()[value['trouble']] case final trouble?)
            key: (trouble: trouble, at: DateTime.parse(value['at'] as String)),
      };
    } catch (_) {
      // none so far
    }
  }

  bool get isRunning => _run != null;

  /// How many are still here
  int get count => _waiting.length;

  /// By reason, the most frequent first
  List<({HideTrouble trouble, int count})> get reasons {
    final counts = <HideTrouble, int>{};
    for (final id in _waiting) {
      final trouble = _why[id]?.trouble ?? HideTrouble.notTried;
      counts[trouble] = (counts[trouble] ?? 0) + 1;
    }
    return [for (final MapEntry(:key, :value) in counts.entries) (trouble: key, count: value)]..sort((a, b) {
      final order = b.count.compareTo(a.count);
      return order != 0 ? order : a.trouble.index.compareTo(b.trouble.index);
    });
  }

  /// Hide: takes these photos off the phone now, on any network. Returns what is still here of them: [files], and items in
  /// Drime ([remoteIds]) with a small copy.
  Future<({int files, int copies})> hide(Set<String> files, Set<String> remoteIds) async {
    while (_run != null) {
      await _run;
    }
    _isRefused = false;
    await _start((id) => files.contains(id) || remoteIds.contains(id));
    return (files: _waiting.intersection(files).length, copies: _waiting.intersection(remoteIds).length);
  }

  /// Unhide: brings back what Hide took off this phone. How many are still to come: they are tried again.
  Future<int> putBack() async {
    // one at a time, or a photo would come twice
    while (_back != null) {
      await _back;
    }
    return _back = _place.putBack().whenComplete(() => _back = null);
  }

  void _postpone() {
    _last = _now();
    _save();
  }

  /// The app came to the front, or with [isOpened] somebody opened the locked folder
  Future<void> resume({bool isOpened = false}) async {
    if (_run case final run?) {
      return run;
    }
    if (isOpened) {
      _isRefused = false;
    }
    final last = _last;
    final now = _now();
    final isEarly = last != null && !last.isAfter(now) && now.difference(last) < pause;
    if (_isRefused || isEarly) {
      return look();
    }
    return _start((_) => false);
  }

  /// "Try Again": all of them, now
  Future<void> tryAgain() async {
    await _run;
    _isRefused = false;
    return _start((_) => true);
  }

  /// Only counts them
  Future<void> look() async {
    _waiting = {...(await _place.files()).keys, ...await _place.copies()};
    changed?.call();
  }

  Future<void> _start(bool Function(String id) isAsked) => _run ??= _work(isAsked).whenComplete(() {
    _run = null;
    changed?.call();
  });

  bool _isDue(String id, bool isAsked) {
    final why = _why[id];
    if (isAsked || why == null) {
      return true;
    }
    final hasFailed = const {
      HideTrouble.upload,
      HideTrouble.unconfirmed,
      HideTrouble.copy,
      HideTrouble.picture,
    }.contains(why.trouble);
    return !hasFailed || why.at.isAfter(_now()) || _now().difference(why.at) >= pauseAfterFailure;
  }

  Future<void> _work(bool Function(String id) isAsked) async {
    final files = await _place.files();
    final copies = await _place.copies();
    _waiting = {...files.keys, ...copies};
    _why.removeWhere((id, _) => !_waiting.contains(id));
    changed?.call();
    if (_waiting.isEmpty) {
      _save();
      return;
    }
    _postpone();
    if (!await _place.isReachable()) {
      _note(_waiting.where((id) => _isDue(id, isAsked(id))).toList(), HideTrouble.offline);
      return _save();
    }

    final due = {
      for (final MapEntry(:key, :value) in files.entries)
        if (_isDue(key, isAsked(key))) key: value,
    };
    if (due.isNotEmpty) {
      try {
        await _hide(due, isAsked);
      } on DrimeException {
        _note(due.keys, HideTrouble.offline);
      }
    }
    final dueCopies = copies.where((id) => _isDue(id, isAsked(id))).toSet();
    if (dueCopies.isNotEmpty) {
      _note(await _place.removeCopies(dueCopies), HideTrouble.copy);
    }
    if (!await _place.isReachable()) {
      // lost on the way: that says nothing about these photos
      final failed = _why.keys.where((id) => _why[id]!.trouble != HideTrouble.refused).toSet();
      _note(failed.intersection({...due.keys, ...dueCopies}), HideTrouble.offline);
    }

    await look();
    // (only what this run asked about counts as a no)
    _isRefused = due.keys.any((id) => _waiting.contains(id) && _why[id]?.trouble == HideTrouble.refused);
    _why.removeWhere((id, _) => !_waiting.contains(id));
    _save();
  }

  Future<void> _hide(Map<String, String?> due, bool Function(String id) isAsked) async {
    final known = [
      for (final MapEntry(:key, :value) in due.entries)
        if (value != null) key,
    ];
    final (:confirmed, :unpictured) = known.isEmpty
        ? (confirmed: const <String>{}, unpictured: const <String>{})
        : await _place.remove(known);
    // of those that are gone nobody asks
    _note(confirmed, HideTrouble.refused);
    _note(unpictured, HideTrouble.picture);
    final missing = due.keys.where((id) => !confirmed.contains(id)).toSet();
    if (missing.isEmpty) {
      return;
    }
    _note(missing, HideTrouble.upload);
    final wait = <String>{};
    final sent = {
      ...await _send(due, missing.where(isAsked)),
      ...await _send(due, missing.where((id) => !isAsked(id)), wait: wait),
    };
    _note(wait, HideTrouble.wifi);
    // (a long video takes a while: it can have been shown again meanwhile)
    final hidden = await _place.files();
    sent.removeWhere((id, _) => !hidden.containsKey(id));
    if (sent.isEmpty) {
      return;
    }
    _note(sent.keys, HideTrouble.unconfirmed);
    final second = await _place.remove(sent.keys.toList(), uploaded: sent);
    _note(second.confirmed, HideTrouble.refused);
    _note(second.unpictured, HideTrouble.picture);
  }

  Future<Map<String, String>> _send(Map<String, String?> due, Iterable<String> ids, {Set<String>? wait}) async =>
      ids.isEmpty ? const {} : _place.send({for (final id in ids) id: due[id]}, wait: wait);

  void _note(Iterable<String> ids, HideTrouble trouble) {
    final at = _now();
    for (final id in ids) {
      _why[id] = (trouble: trouble, at: at);
    }
  }

  void _save() {
    File('${_file.path}.new')
      ..writeAsStringSync(
        jsonEncode({
          'last': _last?.toIso8601String(),
          'refused': _isRefused,
          'why': {
            for (final MapEntry(:key, :value) in _why.entries)
              key: {'trouble': value.trouble.name, 'at': value.at.toIso8601String()},
          },
        }),
        flush: true,
      )
      ..renameSync(_file.path);
  }
}
