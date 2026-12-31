import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/drime/album_talk_rules.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/shared_albums.dart';

/// Drime's own comments on files. Not in Drime's documentation; what its web app uses, tested by the iPhone app
/// (`DrimeComments.swift`). There is no like of a file.
extension DrimeComments on DrimeApi {
  Future<List<TalkComment>> comments(int entry) async =>
      TalkComment.read(await value('GET', 'comments/getAll/$entry', retries: 1), entry);

  /// Never sent twice on its own: Drime may tell the owner of the file.
  Future<void> addComment(String text, int entry) => _change('comments/add', {'id': entry, 'text': text});

  Future<void> deleteComment(int id) => _change('comments/delete', {'id': id});

  Future<void> _change(String path, Map<String, Object?> body) async {
    final answer = await this.json('POST', path, body: body, retries: 0);
    if (answer['status'] != null && answer['status'] != 'success') {
      throw const DrimeException.unexpected();
    }
  }

  /// Which files of a folder were commented on, newest first. A comment that was deleted stays in this list.
  Future<List<({int id, int entry})>> commentActivity(int folder) async {
    final answer = await this.json('GET', 'file-activities/$folder', query: const {'types': 'commented'}, retries: 1);
    return [
      for (final act in answer['activities'] is List ? answer['activities'] as List : const [])
        if (act case {'type': 'commented', 'id': final int id, 'entry_id': final int entry}) (id: id, entry: entry),
    ];
  }
}

/// Likes and comments of the albums shared through Drime (`AlbumTalk.swift`), kept on this phone to show at once and
/// offline. All of it can be read from Drime again.
class AlbumTalk {
  final SharedAlbums shared;
  final File _file;
  final DateTime Function() _now;

  int? _account;
  String _name = '';

  /// Folder → photo → its comments, likes among them; and the newest activity read of each photo
  Map<int, Map<int, List<TalkComment>>> _said = {};
  Map<int, Map<int, int>> _seen = {};
  final Map<int, DateTime> _asked = {};
  final Map<int, Future<void>> _running = {};
  final Set<int> _busy = {};

  AlbumTalk(this.shared, {required Directory directory, DateTime Function()? now})
    : _file = File('${directory.path}/album-talk.json'),
      _now = now ?? DateTime.now;

  DrimeApi get _api => shared.api;

  Future<void> load(DrimeAccount? account) async {
    _account = account?.id;
    _name = account?.name ?? '';
    _said = {};
    _seen = {};
    try {
      final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      if (account == null || json['account'] != account.id) {
        return;
      }
      _said = (json['said'] as Map<String, dynamic>).map(
        (folder, photos) => MapEntry(
          int.parse(folder),
          (photos as Map<String, dynamic>).map(
            (entry, list) => MapEntry(int.parse(entry), [
              for (final comment in list as List) TalkComment.fromJson(comment as Map<String, dynamic>),
            ]),
          ),
        ),
      );
      _seen = (json['seen'] as Map<String, dynamic>).map(
        (folder, seen) => MapEntry(
          int.parse(folder),
          (seen as Map<String, dynamic>).map((entry, id) => MapEntry(int.parse(entry), id as int)),
        ),
      );
    } catch (_) {
      // it is read again
    }
  }

  Future<void> clear(DrimeAccount? next) async {
    _account = next?.id;
    _name = next?.name ?? '';
    _said = {};
    _seen = {};
    _asked.clear();
    _running.clear();
    await _saving.catchError((_) {});
    if (_file.existsSync()) {
      await _file.delete();
    }
  }

  Future<void> _saving = Future.value();

  Future<void> _save() {
    final account = _account;
    return _saving = _saving.catchError((_) {}).then((_) async {
      if (account == null || account != _account) {
        return;
      }
      Map<String, Object?> keyed(Map<int, Object?> map) => map.map((key, value) => MapEntry('$key', value));
      final partial = File('${_file.path}.new');
      await partial.writeAsString(
        jsonEncode({
          'account': account,
          'said': keyed(_said.map((folder, photos) => MapEntry(folder, keyed(photos)))),
          'seen': keyed(_seen.map((folder, seen) => MapEntry(folder, keyed(seen)))),
        }),
        flush: true,
      );
      await partial.rename(_file.path);
    });
  }

  /// Everything said about the photos that are in the album, oldest first
  List<TalkComment> of(int folder) {
    final photos = {for (final photo in shared.require(folder).photos) photo.entry.id};
    return [
      for (final MapEntry(key: entry, value: list) in (_said[folder] ?? const {}).entries)
        if (photos.contains(entry)) ...list,
    ]..sort((a, b) => a.id.compareTo(b.id));
  }

  /// Asks Drime at most once a minute, unless it is [force]d. Offline what is known stays.
  Future<void> refresh(int folder, {bool force = false}) async {
    if (_running[folder] case final running?) {
      return running;
    }
    final asked = _asked[folder];
    if (!force && asked != null && _now().difference(asked) < const Duration(minutes: 1)) {
      return;
    }
    final running = _running[folder] = _load(folder);
    await running.whenComplete(() {
      if (identical(_running[folder], running)) {
        unawaited(_running.remove(folder));
      }
    });
  }

  Future<void> _load(int folder) async {
    final account = _account;
    final photos = [for (final photo in shared.require(folder).photos) photo.entry.id];
    List<({int id, int entry})>? acts;
    try {
      acts = await _api.commentActivity(folder);
    } on DrimeException catch (error) {
      if (error.status == 0) {
        rethrow;
      }
      // a member may not be allowed to ask that
    }
    final wanted = TalkRules.wanted(photos, acts, _seen[folder] ?? const {});
    final newest = acts == null ? const <int, int>{} : TalkRules.newest(acts);
    final got = <int, List<TalkComment>>{};
    for (var start = 0; start < wanted.length; start += 4) {
      await Future.wait([
        for (final entry in wanted.skip(start).take(4))
          _api.comments(entry).then((list) => got[entry] = list, onError: (_) => const <TalkComment>[]),
      ]);
    }
    if (account == null || account != _account) {
      return;
    }
    // photos that left the album take theirs along
    final there = photos.toSet();
    final said = (_said[folder] ??= {})..removeWhere((entry, _) => !there.contains(entry));
    final seen = (_seen[folder] ??= {})..removeWhere((entry, _) => !there.contains(entry));
    for (final MapEntry(key: entry, value: list) in got.entries) {
      if (!_busy.contains(entry)) {
        said[entry] = list;
        if (newest[entry] case final id?) {
          seen[entry] = id;
        }
      }
    }
    _asked[folder] = _now();
    await _save();
  }

  /// One photo, when its comments are opened
  Future<void> reload(int folder, int entry) async {
    final account = _account;
    final list = await _api.comments(entry);
    if (account != _account) {
      return;
    }
    (_said[folder] ??= {})[entry] = list;
    await _save();
  }

  /// Several photos that were added together have one thumb: it goes to the first of them, so that their owner is told
  /// once. To take it back, all own ones on them go.
  Future<void> like(int folder, List<int> entries, {required bool isOn}) async {
    final photos = {for (final photo in shared.require(folder).photos) photo.entry.id};
    final among = entries.where(photos.contains).toList();
    final mine = [
      for (final entry in among)
        for (final comment in _said[folder]?[entry] ?? const <TalkComment>[])
          if (comment.isLike && comment.user == _account) comment,
    ];
    if (among.isEmpty || mine.isNotEmpty == isOn || among.any(_busy.contains)) {
      return;
    }
    _busy.addAll(among);
    try {
      if (isOn) {
        await _changing(folder, {among.first}, () => _api.addComment(TalkComment.like, among.first));
      } else {
        await _changing(folder, {for (final comment in mine) comment.entry}, () async {
          for (final comment in mine) {
            if (comment.id > 0) {
              await _api.deleteComment(comment.id);
            }
          }
        });
      }
    } finally {
      _busy.removeAll(among);
    }
  }

  Future<void> write(int folder, int entry, String raw) async {
    final text = TalkComment.clean(raw);
    if (text.isEmpty) {
      return;
    }
    if (!shared.require(folder).photos.any((photo) => photo.entry.id == entry)) {
      throw const DrimeException(404, 'This photo is no longer in the album.');
    }
    await _api.addComment(text, entry);
    try {
      await reload(folder, entry);
    } on DrimeException {
      // it is in Drime: if only reading it back fails, it is shown as written (with a number of its own until then)
      ((_said[folder] ??= {})[entry] ??= []).add(
        TalkComment(
          id: -_now().millisecondsSinceEpoch,
          entry: entry,
          user: _account,
          name: _name,
          text: text,
          at: _now().toUtc(),
        ),
      );
      await _save();
    }
  }

  /// Only one's own can be deleted.
  Future<void> delete(int folder, int id) async {
    final comment = of(folder).where((comment) => comment.id == id && comment.user == _account).firstOrNull;
    if (comment == null) {
      return;
    }
    await _changing(folder, {comment.entry}, () async => id > 0 ? _api.deleteComment(id) : null);
    _said[folder]?[comment.entry]?.removeWhere((other) => other.id == id && id < 0);
  }

  /// Whether it worked or not, afterwards it shows what Drime has.
  Future<void> _changing(int folder, Set<int> entries, Future<void> Function() work) async {
    Future<void> read() async {
      for (final entry in entries) {
        await reload(folder, entry).catchError((_) {}, test: (error) => error is DrimeException);
      }
    }

    try {
      await work();
    } catch (_) {
      await read();
      rethrow;
    }
    await read();
  }
}
