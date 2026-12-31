import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Takes the place and the captions out of a video (MP4, MOV) before it is shared. Pictures and sound are not touched: what
/// has to go is written over where it stands. Meant for a copy, never for the original.
class VideoDetails {
  final RandomAccessFile _file;
  final bool _location;
  final bool _captions;

  VideoDetails._(this._file, this._location, this._captions);

  /// [location], [captions]: whether they may stay. false: nobody can tell what is in this file, so it must not go out.
  static Future<bool> remove(File file, {required bool location, required bool captions}) async {
    if (location && captions) {
      return true;
    }
    final open = await file.open(mode: FileMode.append);
    try {
      return await VideoDetails._(open, location, captions)._run();
    } on FormatException {
      return false;
    } finally {
      await open.close();
    }
  }

  static const _top = {'ftyp', 'moov', 'mdat', 'free', 'skip', 'wide', 'moof', 'mfra', 'sidx', 'styp', 'ssix', 'pdin'};
  static const _movie = {'mvhd', 'trak', 'mvex', 'iods', 'free', 'skip', 'wide'};
  static const _track = {
    'tkhd',
    'edts',
    'mdia',
    'tref',
    'tapt',
    'load',
    'txas',
    'clip',
    'matt',
    'free',
    'skip',
    'wide',
  };

  /// Kinds of tracks that are only what is seen and heard. Others can hold the way that was taken.
  static const _seen = {'vide', 'soun', 'auxv', 'pict', 'tmcd', 'sbtl', 'subt', 'clcp', 'text'};

  static const _captionBoxes = {'©des', 'desc', '©cmt', 'dscp', '©inf', 'titl', '©nam', '©key', 'kywd'};
  static const _captionWords = ['description', 'comment', 'title', 'keywords', 'information', ..._captionBoxes];
  static const _placeWords = ['location', 'ISO6709', '©xyz', 'loci'];

  Future<bool> _run() async {
    var end = await _file.length();
    final boxes = <_Box>[];
    for (var at = 0; at < end;) {
      final box = await _box(at, end);
      if (box == null) {
        if (!boxes.any((box) => box.type == 'moov') || !boxes.any((box) => box.type == 'mdat')) {
          return false;
        }
        // something a camera hung on to the end, which no player needs
        await _file.truncate(at);
        end = at;
        break;
      }
      boxes.add(box);
      at = box.end;
    }
    final movie = boxes.where((box) => box.type == 'moov').firstOrNull;
    if (movie == null) {
      return false;
    }
    final isInPieces = boxes.any((box) => box.type == 'moof');
    for (final box in boxes) {
      if (!_top.contains(box.type)) {
        await _wipe(box);
      }
    }
    for (final box in await _inside(movie)) {
      if (box.type == 'cmov') {
        return false;
      }
      if (box.type == 'trak') {
        if (!await _cleanTrack(box, isInPieces: isInPieces)) {
          return false;
        }
      } else if (!_movie.contains(box.type)) {
        await _clean(box);
      }
    }
    return true;
  }

  Future<bool> _cleanTrack(_Box track, {required bool isInPieces}) async {
    final parts = await _inside(track);
    final media = parts.where((box) => box.type == 'mdia').firstOrNull;
    final handler = media == null ? null : (await _inside(media)).where((box) => box.type == 'hdlr').firstOrNull;
    if (handler == null) {
      return false;
    }
    if (!_seen.contains(latin1.decode(await _bytes(handler.start + 8, 4)))) {
      if (isInPieces || !await _wipeSamples(media!)) {
        return false;
      }
      await _wipe(track);
      return true;
    }
    for (final box in parts) {
      if (!_track.contains(box.type)) {
        await _clean(box);
      }
    }
    return true;
  }

  /// One that says something about the video
  Future<void> _clean(_Box box) async {
    if (!_location && !_captions || box.type != 'udta' && box.type != 'meta') {
      return _wipe(box);
    }
    if (box.type == 'meta') {
      // (its own list of names: all or nothing)
      const most = 4 * 1024 * 1024;
      final text = box.length > most ? null : latin1.decode(await _bytes(box.start, box.length));
      final words = _captions ? _placeWords : _captionWords;
      return text == null || words.any(text.contains) ? _wipe(box) : null;
    }
    for (final part in await _inside(box, isLoose: true)) {
      final isCaption = _captionBoxes.contains(part.type);
      if (part.type == 'meta') {
        await _clean(part);
      } else if (_captions ? !isCaption : isCaption) {
        // (when the place has to go, only what is known to be a caption stays)
        await _wipe(part);
      }
    }
  }

  /// The data of a track lie among those of the others.
  Future<bool> _wipeSamples(_Box media) async {
    Future<_Box?> find(_Box? parent, String type) async =>
        parent == null ? null : (await _inside(parent)).where((box) => box.type == type).firstOrNull;
    final table = await find(await find(media, 'minf'), 'stbl');
    if (table == null) {
      return false;
    }
    final lists = {for (final box in await _inside(table)) box.type: box};
    final sizes = lists['stsz'];
    final chunks = lists['stsc'];
    final offsets = lists['stco'] ?? lists['co64'];
    if (sizes == null || chunks == null || offsets == null) {
      return false;
    }
    final size = await _data(sizes);
    final chunk = await _data(chunks);
    final offset = await _data(offsets);
    final one = size.getUint32(4);
    final count = size.getUint32(8);
    final isLong = offsets.type == 'co64';
    final runs = chunk.getUint32(4);
    var run = 0;
    var sample = 0;
    for (var n = 0; n < offset.getUint32(4) && sample < count; n++) {
      while (run + 1 < runs && chunk.getUint32(8 + 12 * (run + 1)) <= n + 1) {
        run++;
      }
      var length = 0;
      for (var i = runs == 0 ? 0 : chunk.getUint32(12 + 12 * run); i > 0 && sample < count; i--, sample++) {
        length += one > 0 ? one : size.getUint32(12 + 4 * sample);
      }
      await _zero(isLong ? offset.getUint64(8 + 8 * n) : offset.getUint32(8 + 4 * n), length);
    }
    return sample == count;
  }

  // Bytes

  Future<ByteData> _data(_Box box) async => ByteData.sublistView(await _bytes(box.start, box.length));

  Future<Uint8List> _bytes(int from, int length) async {
    await _file.setPosition(from);
    final bytes = await _file.read(length);
    return bytes.length == length ? bytes : throw const FormatException();
  }

  Future<void> _zero(int from, int length) async {
    if (from < 0 || length < 0 || from + length > await _file.length()) {
      throw const FormatException();
    }
    await _file.setPosition(from);
    final nothing = Uint8List(min(length, 1 << 20));
    for (var left = length; left > 0; left -= nothing.length) {
      await _file.writeFrom(nothing, 0, min(left, nothing.length));
    }
  }

  /// The box stays as long as it is, so that everything behind it is found where it was.
  Future<void> _wipe(_Box box) async {
    await _file.setPosition(box.from + 4);
    await _file.writeFrom(latin1.encode('free'));
    await _zero(box.start, box.length);
  }

  /// null: there is none
  Future<_Box?> _box(int at, int end) async {
    if (end - at < 8) {
      return null;
    }
    final head = await _bytes(at, min(16, end - at));
    final data = ByteData.sublistView(head);
    var size = data.getUint32(0);
    var start = at + 8;
    if (size == 1 && head.length == 16) {
      size = data.getUint64(8);
      start += 8;
    } else if (size == 0) {
      size = end - at;
    }
    final type = latin1.decode(head.sublist(4, 8));
    final isName = type.codeUnits.every((unit) => unit >= 32 && unit != 127);
    return !isName || size < start - at || at + size > end ? null : _Box(type, at, start, at + size);
  }

  /// [isLoose]: may end with something that is no box
  Future<List<_Box>> _inside(_Box parent, {bool isLoose = false}) async {
    final boxes = <_Box>[];
    for (var at = parent.start; at < parent.end;) {
      final box = await _box(at, parent.end);
      if (box == null) {
        if (isLoose || parent.end - at < 8) {
          await _zero(at, parent.end - at);
          break;
        }
        throw const FormatException();
      }
      boxes.add(box);
      at = box.end;
    }
    return boxes;
  }
}

class _Box {
  final String type;
  final int from;

  /// Of what is in it
  final int start;
  final int end;

  const _Box(this.type, this.from, this.start, this.end);

  int get length => end - start;
}
