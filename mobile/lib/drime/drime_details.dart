import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_media_details.dart';

/// The [DrimeDetails] of the files in Drime, which Drime itself does not tell. Read from the beginning of each file, a
/// few at a time and only when [isFree] says that data costs nothing, and kept on this phone.
class DrimeDetailsStore {
  static const _workers = 3;

  /// After Drime or the network failed
  static const _pause = Duration(minutes: 5);

  /// How often what was read so far is written down and shown
  final Duration every;
  final DrimeApi api;
  final DrimeLibrary library;
  final File _file;
  final Future<bool> Function() isFree;

  /// Told when there are new details
  void Function()? changed;

  /// By file in Drime, with its size, because a new version has the same ID
  final _known = <int, (int, DrimeDetails)>{};
  final _reading = <int, Future<void>>{};
  bool _isRunning = false;
  bool _isClosed = false;
  Timer? _writing;
  Timer? _again;

  /// Goes up when another account is connected
  int _round = 0;

  DrimeDetailsStore(
    this.api,
    this.library, {
    required Directory directory,
    required this.isFree,
    this.every = const Duration(seconds: 30),
  }) : _file = File('${directory.path}/details.json');

  DrimeDetails? of(DrimeEntry entry) => switch (_known[entry.id]) {
    (final size, final details) when size == entry.size => details,
    _ => null,
  };

  /// Read by a version that did not look how a video is stored, or for the video of a motion photo. Only the kind Apple's
  /// cameras write can be ProRes or Spatial, and what they take is no motion photo of Android.
  bool _isOld(DrimeEntry entry) => switch (of(entry)) {
    final known? =>
      known.duration != null && known.codec == null && entry.name.toLowerCase().endsWith('.mov') ||
          known.clip == null && known.make != 'Apple' && _mayHoldClip(entry),
    null => false,
  };

  static bool _mayHoldClip(DrimeEntry entry) =>
      const {'jpg', 'jpeg', 'heic', 'heif'}.contains(DrimeApi.extension(entry.name));

  Future<void> load() async {
    try {
      final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      for (final MapEntry(key: id, value: file) in json.entries) {
        final [size, details] = file as List;
        _known[int.parse(id)] = (size as int, DrimeDetails.fromJson(details as Map<String, dynamic>));
      }
    } on FileSystemException {
      return;
    } catch (_) {
      _known.clear();
    }
  }

  Future<void> clear() async {
    _round++;
    _writing?.cancel();
    _writing = null;
    _known.clear();
    if (_file.existsSync()) {
      await _file.delete();
    }
  }

  Future<void> close() async {
    _isClosed = true;
    _again?.cancel();
    if (_writing case final timer?) {
      timer.cancel();
      _writing = null;
      await _write();
    }
  }

  Future<void> _write() async {
    final partial = File('${_file.path}.new');
    await partial.writeAsString(
      jsonEncode({
        for (final MapEntry(key: id, value: (size, details)) in _known.entries) '$id': [size, details.toJson()],
      }),
      flush: true,
    );
    await partial.rename(_file.path);
  }

  void _set(DrimeEntry entry, DrimeDetails details) {
    _known[entry.id] = (entry.size, details);
    if (!_isClosed) {
      _writing ??= Timer(every, () async {
        _writing = null;
        changed?.call();
        try {
          await _write();
        } on FileSystemException {
          // read again the next time
        }
      });
    }
  }

  /// Reads everything that is missing, the newest first. Does nothing while it is already at it.
  Future<void> run() async {
    if (_isRunning || _isClosed) {
      return;
    }
    _isRunning = true;
    _again?.cancel();
    final round = _round;
    var isCutOff = false;
    try {
      final missing = library.items.where((item) => !item.isTrashed && of(item.entry) == null).toList()
        ..sort((a, b) => a.taken.compareTo(b.taken));
      // (taken from the end: these come last)
      missing.insertAll(0, library.items.where((item) => !item.isTrashed && _isOld(item.entry)));
      Future<void> worker() async {
        while (missing.isNotEmpty && !isCutOff && !_isClosed && round == _round) {
          final item = missing.removeLast();
          try {
            if (!await isFree()) {
              isCutOff = true;
              return;
            }
            await read(item.entry);
          } catch (_) {
            isCutOff = true;
          }
        }
      }

      await Future.wait([for (var i = 0; i < _workers; i++) worker()]);
    } finally {
      _isRunning = false;
    }
    if (isCutOff && !_isClosed) {
      _again = Timer(_pause, () => unawaited(run()));
    }
  }

  /// One the person is looking at, whatever the connection
  void want(DrimeEntry entry) {
    if (of(entry) == null) {
      unawaited(read(entry).catchError((_) {}));
    }
  }

  /// Pictures a second of a video, read now if an earlier version did not look for that
  Future<double?> frameRate(DrimeEntry entry) async {
    if (of(entry)?.frameRate == null) {
      await read(entry, again: true);
    }
    return of(entry)?.frameRate;
  }

  Future<void> read(DrimeEntry entry, {bool again = false}) =>
      _reading[entry.id] ??= _read(entry, again).whenComplete(() {
        unawaited(_reading.remove(entry.id));
      });

  Future<void> _read(DrimeEntry entry, bool again) async {
    if (of(entry) != null && !_isOld(entry) && !again) {
      return;
    }
    final round = _round;
    DrimeDetails details;
    try {
      details = await DrimeMediaReader(entry.size, (from, length) => part(entry, from, length)).read();
    } on DrimeException catch (error) {
      if (error.status != 403 && error.status != 404) {
        rethrow;
      }
      if (of(entry) != null) {
        return;
      }
      details = const DrimeDetails();
    }
    if (round != _round) {
      return;
    }
    final known = of(entry);
    // (what was known stays when the file says nothing now)
    final found = known == null || details.codec != null || details.clip != null ? details : known;
    if (found.clip == null && _mayHoldClip(entry)) {
      // looked, and found no video inside: not read again
      _set(entry, found.withClip(0));
    } else if (!identical(found, known)) {
      _set(entry, found);
    }
  }

  /// [length] bytes of a file in Drime, from [from] on
  Future<Uint8List> part(DrimeEntry entry, int from, int length) async {
    final reply = await api.download(entry.hash, range: 'bytes=$from-${from + length - 1}');
    final bytes = BytesBuilder(copy: false);
    // a server that sends the whole file is left after the part that is needed
    var skip = reply.statusCode == HttpStatus.partialContent ? 0 : from;
    await for (final chunk in reply.timeout(const Duration(seconds: 30))) {
      if (skip >= chunk.length) {
        skip -= chunk.length;
        continue;
      }
      bytes.add(skip == 0 ? chunk : chunk.sublist(skip));
      skip = 0;
      if (bytes.length >= length) {
        break;
      }
    }
    final all = bytes.takeBytes();
    return Uint8List.sublistView(all, 0, min(length, all.length));
  }

  /// From the file on this phone that was just sent
  Future<void> readFrom(File file, DrimeEntry entry) async {
    if (of(entry) == null) {
      _set(entry, await readFile(file));
    }
  }

  static Future<DrimeDetails> readFile(File file) async {
    final open = await file.open();
    try {
      return await DrimeMediaReader(await open.length(), (from, length) async {
        await open.setPosition(from);
        return open.read(length);
      }).read();
    } finally {
      await open.close();
    }
  }
}
