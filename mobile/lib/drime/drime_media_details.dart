import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// What a picture or video says about itself: size, camera, time, place. Everything can be missing.
class DrimeDetails {
  /// As shown, with the rotation applied
  final int? width;
  final int? height;
  final Duration? duration;
  final String? make;
  final String? model;
  final String? lens;
  final double? aperture;

  /// In seconds
  final double? exposure;
  final double? focalLength;
  final int? iso;
  final double? latitude;
  final double? longitude;

  /// Of a video, four letters as in the file; empty when it names none
  final String? codec;

  /// Made for two eyes. null: it does not say so.
  final bool? isSpatial;

  /// When it was taken, as the file says. Only for the backup, it is not kept with the others.
  final DateTime? taken;

  /// Pictures a second of a video; 0 when the file does not say
  final double? frameRate;

  /// Of a motion photo of Android: the length of the video at the end of the file. 0: there is none; null: the file is
  /// of a kind that can't have one, or was read by a version that did not look.
  final int? clip;

  const DrimeDetails({
    this.width,
    this.height,
    this.duration,
    this.make,
    this.model,
    this.lens,
    this.aperture,
    this.exposure,
    this.focalLength,
    this.iso,
    this.latitude,
    this.longitude,
    this.codec,
    this.isSpatial,
    this.frameRate,
    this.taken,
    this.clip,
  });

  DrimeDetails withClip(int clip) => DrimeDetails.fromJson({...toJson(), 'clip': clip});

  factory DrimeDetails.fromJson(Map<String, dynamic> json) {
    int? whole(String key) => (json[key] as num?)?.toInt();
    double? number(String key) => (json[key] as num?)?.toDouble();
    final milliseconds = whole('ms');
    return DrimeDetails(
      width: whole('w'),
      height: whole('h'),
      duration: milliseconds == null ? null : Duration(milliseconds: milliseconds),
      make: json['make'] as String?,
      model: json['model'] as String?,
      lens: json['lens'] as String?,
      aperture: number('f'),
      exposure: number('s'),
      focalLength: number('mm'),
      iso: whole('iso'),
      latitude: number('la'),
      longitude: number('lo'),
      codec: json['codec'] as String?,
      isSpatial: json['3d'] as bool?,
      frameRate: number('fps'),
      clip: whole('clip'),
    );
  }

  Map<String, Object> toJson() => {
    'w': ?width,
    'h': ?height,
    'ms': ?duration?.inMilliseconds,
    'make': ?make,
    'model': ?model,
    'lens': ?lens,
    'f': ?aperture,
    's': ?exposure,
    'mm': ?focalLength,
    'iso': ?iso,
    'la': ?latitude,
    'lo': ?longitude,
    'codec': ?codec,
    '3d': ?isSpatial,
    'fps': ?frameRate,
    'clip': ?clip,
  };

  /// As photo apps write it: 1/125
  String? get exposureText {
    final seconds = exposure;
    return seconds == null || seconds <= 0
        ? null
        : seconds >= 0.3
        ? '${double.parse(seconds.toStringAsFixed(1))}'
        : '1/${(1 / seconds).round()}';
  }
}

/// Reads [length] bytes from [from] on; fewer at the end of the file.
typedef DrimeReadPart = Future<Uint8List> Function(int from, int length);

/// Finds the [DrimeDetails] in as little of a file as possible, because it is read over the network: the beginning, and
/// for videos also the table that is often at the end.
class DrimeMediaReader {
  final int size;
  final DrimeReadPart _read;

  /// The parts read so far
  final _parts = <(int, Uint8List)>[];

  DrimeMediaReader(this.size, this._read);

  static const _first = 64 * 1024;

  /// More than any table of a normal video
  static const _most = 8 * 1024 * 1024;

  /// Empty for a kind of file it does not know. Throws what the reading throws.
  Future<DrimeDetails> read() async {
    try {
      final start = await _at(0, min(size, 16));
      if (start.length < 12) {
        return const DrimeDetails();
      }
      final data = ByteData.sublistView(start);
      if (data.getUint16(0) == 0xFFD8) {
        return await _jpeg();
      }
      if (data.getUint32(0) == 0x89504E47) {
        return await _png();
      }
      if (_text(start, 0, 4) == 'RIFF' && _text(start, 8, 4) == 'WEBP') {
        return await _webp();
      }
      if (_text(start, 0, 3) == 'GIF') {
        return DrimeDetails(width: data.getUint16(6, Endian.little), height: data.getUint16(8, Endian.little));
      }
      if (_text(start, 0, 4) case 'II*\u0000' || 'MM\u0000*') {
        return _Exif.read(await _at(0, min(size, 4 * _first))).details(null, null);
      }
      if (const {'ftyp', 'moov', 'mdat', 'wide', 'free', 'skip'}.contains(_text(start, 4, 4))) {
        return await _boxes();
      }
    } on RangeError {
      // cut off or damaged
    } on FormatException {
      // the same
    }
    return const DrimeDetails();
  }

  Future<Uint8List> _at(int from, int length) async {
    final end = min(from + length, size);
    if (from < 0 || from >= end) {
      return Uint8List(0);
    }
    for (final (start, bytes) in _parts) {
      if (start <= from && end <= start + bytes.length) {
        return Uint8List.sublistView(bytes, from - start, end - start);
      }
    }
    final bytes = await _read(from, min(max(end - from, _first), size - from));
    if (bytes.length < end - from) {
      throw const FormatException('Less than asked for');
    }
    _parts.add((from, bytes));
    return Uint8List.sublistView(bytes, 0, end - from);
  }

  static String _text(Uint8List bytes, int at, int length) => String.fromCharCodes(bytes, at, at + length);

  Future<DrimeDetails> _jpeg() async {
    int? width;
    int? height;
    _Exif? exif;
    var clip = 0;
    var at = 2;
    for (var i = 0; i < 100; i++) {
      final head = await _at(at, 10);
      if (head.length < 10 || head[0] != 0xFF) {
        break;
      }
      final marker = head[1];
      if (marker == 0xFF) {
        at++;
        continue;
      }
      final data = ByteData.sublistView(head);
      final length = data.getUint16(2);
      if (marker == 0xE1 && exif == null && length >= 8 && _text(head, 4, 4) == 'Exif') {
        exif = _Exif.tryRead(Uint8List.sublistView(await _at(at + 4, length - 2), 6));
      }
      if (marker == 0xE1 && length > _xmp.length && _text(head, 4, 6) == 'http:/') {
        final segment = await _at(at + 4, length - 2);
        if (_text(segment, 0, min(_xmp.length, segment.length)) == _xmp) {
          clip = _clipLength(latin1.decode(Uint8List.sublistView(segment, _xmp.length)));
        }
      }
      final isFrame = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
      if (isFrame) {
        height = data.getUint16(5);
        width = data.getUint16(7);
      }
      if (isFrame || marker == 0xDA || marker == 0xD9) {
        break;
      }
      at += 2 + length;
    }
    return (exif ?? _Exif.none).details(width, height).withClip(await _isVideo(size - clip) ? clip : 0);
  }

  /// What XMP starts with in a JPEG
  static const _xmp = 'http://ns.adobe.com/xap/1.0/\u0000';

  /// The length of the video that the XMP of a motion photo names: the last item of its container (`MotionPhoto`), or
  /// how far from the end it starts (the older `MicroVideo`).
  static int _clipLength(String xmp) {
    final item = RegExp('<[^<>]*Semantic="MotionPhoto"[^<>]*>').firstMatch(xmp)?.group(0);
    final length = item == null
        ? RegExp('MicroVideoOffset(?:="|>)([0-9]+)').firstMatch(xmp)?.group(1)
        : RegExp('Length="([0-9]+)"').firstMatch(item)?.group(1);
    return int.tryParse(length ?? '') ?? 0;
  }

  /// Whether a video starts at [at]: what a file says about itself is not taken for granted
  Future<bool> _isVideo(int at) async {
    if (at <= 0 || at >= size) {
      return false;
    }
    final head = await _at(at, 12);
    return head.length == 12 && _text(head, 4, 4) == 'ftyp';
  }

  /// The length of the video in a motion photo of the HEIC kind, which has a box of its own after [from]
  Future<int> _videoBox(int from) async {
    var at = from;
    for (var i = 0; i < 20 && at + 16 <= size; i++) {
      final head = await _at(at, 16);
      final data = ByteData.sublistView(head);
      var length = data.getUint32(0);
      var header = 8;
      if (length == 1) {
        length = data.getUint64(8);
        header = 16;
      } else if (length == 0) {
        length = size - at;
      }
      if (length < header) {
        break;
      }
      // (only at the end can it be told apart by its length)
      if (_text(head, 4, 4) == 'mpvd') {
        return at + length == size && await _isVideo(at + header) ? length - header : 0;
      }
      at += length;
    }
    return 0;
  }

  Future<DrimeDetails> _png() async {
    final head = ByteData.sublistView(await _at(16, 8));
    _Exif? exif;
    var at = 8;
    for (var i = 0; i < 50 && exif == null; i++) {
      final chunk = await _at(at, 8);
      if (chunk.length < 8) {
        break;
      }
      final length = ByteData.sublistView(chunk).getUint32(0);
      switch (_text(chunk, 4, 4)) {
        case 'eXIf' when length < _most:
          exif = _Exif.tryRead(await _at(at + 8, length));
        case 'IDAT' || 'IEND':
          i = 50;
      }
      at += 12 + length;
    }
    return (exif ?? _Exif.none).details(head.getUint32(0), head.getUint32(4));
  }

  Future<DrimeDetails> _webp() async {
    int? width;
    int? height;
    _Exif? exif;
    var at = 12;
    for (var i = 0; i < 20; i++) {
      final chunk = await _at(at, 18);
      if (chunk.length < 18) {
        break;
      }
      final data = ByteData.sublistView(chunk);
      final length = data.getUint32(4, Endian.little);
      switch (_text(chunk, 0, 4)) {
        case 'VP8X':
          width = 1 + (data.getUint32(12, Endian.little) & 0xFFFFFF);
          height = 1 + (data.getUint32(14, Endian.little) >> 8);
        case 'VP8 ' when width == null:
          final frame = ByteData.sublistView(await _at(at + 14, 4));
          width = frame.getUint16(0, Endian.little) & 0x3FFF;
          height = frame.getUint16(2, Endian.little) & 0x3FFF;
        case 'VP8L' when width == null:
          final bits = data.getUint32(9, Endian.little);
          width = 1 + (bits & 0x3FFF);
          height = 1 + ((bits >> 14) & 0x3FFF);
        case 'EXIF' when length < _most:
          final bytes = await _at(at + 8, length);
          exif = _Exif.tryRead(_text(bytes, 0, 4) == 'Exif' ? Uint8List.sublistView(bytes, 6) : bytes);
      }
      at += 8 + length + (length & 1);
    }
    return (exif ?? _Exif.none).details(width, height);
  }

  /// HEIC, AVIF, MP4 and MOV
  Future<DrimeDetails> _boxes() async {
    var at = 0;
    for (var i = 0; i < 1000 && at + 8 <= size; i++) {
      final head = await _at(at, 16);
      if (head.length < 8) {
        break;
      }
      final data = ByteData.sublistView(head);
      var length = data.getUint32(0);
      var header = 8;
      if (length == 1) {
        length = data.getUint64(8);
        header = 16;
      } else if (length == 0) {
        length = size - at;
      }
      if (length < header) {
        break;
      }
      final type = _text(head, 4, 4);
      if ((type == 'moov' || type == 'meta') && length <= _most) {
        final content = await _at(at + header, length - header);
        if (type == 'moov') {
          return _Movie(content).details();
        }
        final details = await _heic(content);
        return details.withClip(await _videoBox(at + length));
      }
      at += length;
    }
    return const DrimeDetails();
  }

  /// The boxes inside [bytes], which starts after the header of the box around them
  static Iterable<(String, Uint8List)> _inside(Uint8List bytes, [int from = 0]) sync* {
    var at = from;
    final data = ByteData.sublistView(bytes);
    while (at + 8 <= bytes.length) {
      var length = data.getUint32(at);
      var header = 8;
      if (length == 1 && at + 16 <= bytes.length) {
        length = data.getUint64(at + 8);
        header = 16;
      } else if (length == 0) {
        length = bytes.length - at;
      }
      if (length < header || at + length > bytes.length) {
        return;
      }
      yield (_text(bytes, at + 4, 4), Uint8List.sublistView(bytes, at + header, at + length));
      at += length;
    }
  }

  Future<DrimeDetails> _heic(Uint8List meta) async {
    final boxes = {for (final (type, content) in _inside(meta, 4)) type: content};
    int? width;
    int? height;
    var turned = false;
    if (boxes['iprp'] case final properties?) {
      for (final (type, list) in _inside(properties)) {
        if (type != 'ipco') {
          continue;
        }
        for (final (type, content) in _inside(list)) {
          final data = ByteData.sublistView(content);
          switch (type) {
            // the tiles and small versions have a size as well: the picture is the largest
            case 'ispe' when data.getUint32(4) * data.getUint32(8) > (width ?? 0) * (height ?? 0):
              width = data.getUint32(4);
              height = data.getUint32(8);
            case 'irot':
              turned = data.getUint8(0) & 1 == 1;
          }
        }
      }
    }
    _Exif? exif;
    final id = boxes['iinf'] == null ? null : _exifItem(boxes['iinf']!);
    final place = id == null || boxes['iloc'] == null ? null : _placeOf(id, boxes['iloc']!);
    if (place != null && place.$2 > 10 && place.$2 < _most) {
      final bytes = await _at(place.$1, place.$2);
      exif = _Exif.tryRead(Uint8List.sublistView(bytes, 4 + ByteData.sublistView(bytes).getUint32(0)));
    }
    // a pair of pictures, one for each eye
    final isPair = _inside(boxes['grpl'] ?? Uint8List(0)).any((group) => group.$1 == 'ster');
    // the rotation is in `irot`, Exif only repeats it
    return (exif ?? _Exif.none).details(
      turned ? height : width,
      turned ? width : height,
      rotate: false,
      isSpatial: isPair ? true : null,
    );
  }

  static int? _exifItem(Uint8List list) {
    final version = list[0];
    for (final (type, item) in _inside(list, version == 0 ? 6 : 8)) {
      if (type != 'infe' || item[0] < 2) {
        continue;
      }
      final data = ByteData.sublistView(item);
      final isShort = item[0] == 2;
      if (_text(item, isShort ? 8 : 10, 4) == 'Exif') {
        return isShort ? data.getUint16(4) : data.getUint32(4);
      }
    }
    return null;
  }

  /// Where in the file the item [wanted] is, and how long
  static (int, int)? _placeOf(int wanted, Uint8List table) {
    final data = ByteData.sublistView(table);
    var at = 4;
    int number(int bytes) {
      var value = 0;
      for (var i = 0; i < bytes; i++) {
        value = value << 8 | table[at++];
      }
      return value;
    }

    final version = table[0];
    final sizes = data.getUint16(at);
    at += 2;
    final count = number(version < 2 ? 2 : 4);
    for (var i = 0; i < count; i++) {
      final id = number(version < 2 ? 2 : 4);
      final method = version == 0 ? 0 : number(2) & 15;
      number(2);
      final base = number(sizes >> 4 & 15);
      final extents = number(2);
      (int, int)? first;
      for (var e = 0; e < extents; e++) {
        if (version > 0) {
          number(sizes & 15);
        }
        final offset = number(sizes >> 12);
        final length = number(sizes >> 8 & 15);
        first ??= (base + offset, length);
      }
      if (id == wanted) {
        return method == 0 ? first : null;
      }
    }
    return null;
  }
}

/// The `moov` box of a video
class _Movie {
  final Uint8List bytes;

  const _Movie(this.bytes);

  DrimeDetails details() {
    int? width;
    int? height;
    Duration? duration;
    DateTime? taken;
    (double, double)? place;
    (String, bool)? picture;
    var frameRate = 0.0;
    final said = <String, String>{};
    for (final (type, content) in DrimeMediaReader._inside(bytes)) {
      final data = ByteData.sublistView(content);
      switch (type) {
        case 'mvhd':
          final long = content[0] == 1;
          final scale = data.getUint32(long ? 20 : 12);
          final length = long ? data.getUint64(24) : data.getUint32(16);
          if (scale > 0) {
            duration = Duration(milliseconds: length * 1000 ~/ scale);
          }
          taken = _since1904(long ? data.getUint64(4) : data.getUint32(4));
        case 'trak':
          for (final (type, head) in DrimeMediaReader._inside(content)) {
            if (type != 'tkhd') {
              continue;
            }
            final data = ByteData.sublistView(head);
            final matrix = head[0] == 1 ? 52 : 40;
            final w = data.getUint32(matrix + 36) >> 16;
            final h = data.getUint32(matrix + 40) >> 16;
            if (w * h > (width ?? 0) * (height ?? 0)) {
              picture = _picture(content);
              frameRate = _frameRate(content);
              final turned = data.getInt32(matrix) == 0 && data.getInt32(matrix + 4) != 0;
              width = turned ? h : w;
              height = turned ? w : h;
            }
          }
        case 'udta':
          for (final (type, value) in DrimeMediaReader._inside(content)) {
            if (type == '\u00A9xyz' && value.length > 4) {
              place = _place(latin1.decode(Uint8List.sublistView(value, 4)));
            } else if (type == 'loci') {
              // a name, its end, what the place is for, then longitude before latitude
              final at = value.indexOf(0, 6) + 2;
              final data = ByteData.sublistView(value);
              place ??= _Exif.placeOrNull(data.getInt32(at + 4) / 65536, data.getInt32(at) / 65536);
            } else if (type == 'meta') {
              said.addAll(_said(value));
            }
          }
        case 'meta':
          said.addAll(_said(content));
      }
    }
    place = _place(said['com.apple.quicktime.location.ISO6709'] ?? '') ?? place;
    return DrimeDetails(
      width: width,
      height: height,
      duration: duration,
      make: said['com.apple.quicktime.make'],
      model: said['com.apple.quicktime.model'],
      latitude: place?.$1,
      longitude: place?.$2,
      codec: picture?.$1 ?? '',
      isSpatial: (picture?.$2 ?? false) ? true : null,
      frameRate: frameRate,
      taken: DateTime.tryParse(said['com.apple.quicktime.creationdate'] ?? '')?.toUtc() ?? taken,
    );
  }

  /// Many programs leave the date at the beginning of their time: 1904, or 1970.
  static DateTime? _since1904(int seconds) {
    if (seconds <= 0 || seconds > 0xFFFFFFFF) {
      return null;
    }
    final date = DateTime.utc(1904).add(Duration(seconds: seconds));
    return date.year < 1980 || date.isAfter(DateTime.now().add(const Duration(days: 1))) ? null : date;
  }

  /// How many pictures the track has, by how long it is
  static double _frameRate(Uint8List track) {
    Uint8List? box(Uint8List? bytes, String name) =>
        bytes == null ? null : DrimeMediaReader._inside(bytes).where((box) => box.$1 == name).firstOrNull?.$2;
    final media = box(track, 'mdia');
    final head = box(media, 'mdhd');
    final times = box(box(box(media, 'minf'), 'stbl'), 'stts');
    if (head == null || times == null) {
      return 0;
    }
    final data = ByteData.sublistView(head);
    final long = head[0] == 1;
    final scale = data.getUint32(long ? 20 : 12);
    final length = long ? data.getUint64(24) : data.getUint32(16);
    final list = ByteData.sublistView(times);
    var pictures = 0;
    for (var i = 0, at = 8; i < list.getUint32(4) && at + 8 <= times.length; i++, at += 8) {
      pictures += list.getUint32(at);
    }
    return length == 0 ? 0 : (pictures * scale / length * 10).round() / 10;
  }

  /// How the pictures of a track are stored, and whether they are for two eyes (Apple's `vexu` with `eyes`)
  static (String, bool)? _picture(Uint8List track) {
    var bytes = track;
    for (final name in const ['mdia', 'minf', 'stbl', 'stsd']) {
      final box = DrimeMediaReader._inside(bytes).where((box) => box.$1 == name).firstOrNull;
      if (box == null) {
        return null;
      }
      bytes = box.$2;
    }
    final entry = DrimeMediaReader._inside(bytes, 8).firstOrNull;
    if (entry == null) {
      return null;
    }
    final (codec, content) = entry;
    final isSpatial =
        content.length > 78 &&
        DrimeMediaReader._inside(
          content,
          78,
        ).any((box) => box.$1 == 'vexu' && DrimeMediaReader._inside(box.$2).any((part) => part.$1 == 'eyes'));
    return (codec, isSpatial);
  }

  /// Apple's list of names and values
  static Map<String, String> _said(Uint8List meta) {
    final isApple = DrimeMediaReader._text(meta, 4, 4) == 'hdlr';
    final boxes = {for (final (type, content) in DrimeMediaReader._inside(meta, isApple ? 0 : 4)) type: content};
    final (keys, values) = (boxes['keys'], boxes['ilst']);
    if (keys == null || values == null) {
      return const {};
    }
    final names = [for (final (_, name) in DrimeMediaReader._inside(keys, 8)) utf8.decode(name, allowMalformed: true)];
    final said = <String, String>{};
    var at = 0;
    final data = ByteData.sublistView(values);
    while (at + 8 <= values.length) {
      final length = data.getUint32(at);
      if (length < 8 || at + length > values.length) {
        break;
      }
      final index = data.getUint32(at + 4) - 1;
      for (final (type, value) in DrimeMediaReader._inside(Uint8List.sublistView(values, at + 8, at + length))) {
        if (type == 'data' && value.length > 8 && value[3] == 1 && index >= 0 && index < names.length) {
          said[names[index]] = utf8.decode(Uint8List.sublistView(value, 8), allowMalformed: true);
        }
      }
      at += length;
    }
    return said;
  }

  /// +30.7046+076.7179+321.0/
  static (double, double)? _place(String text) {
    final match = RegExp(r'^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)').firstMatch(text);
    final (latitude, longitude) = (double.tryParse(match?[1] ?? ''), double.tryParse(match?[2] ?? ''));
    return _Exif.placeOrNull(latitude, longitude);
  }
}

/// A TIFF directory, as cameras write it into pictures
class _Exif {
  final Map<int, Object> _main;
  final Map<int, Object> _photo;
  final Map<int, Object> _gps;

  const _Exif(this._main, this._photo, this._gps);

  static const none = _Exif({}, {}, {});

  static _Exif? tryRead(Uint8List bytes) {
    try {
      return read(bytes);
    } on RangeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  static _Exif read(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final endian = switch (data.getUint16(0)) {
      0x4949 => Endian.little,
      0x4D4D => Endian.big,
      _ => throw const FormatException('Not Exif'),
    };
    final main = _directory(data, data.getUint32(4, endian), endian);
    Map<int, Object> below(int tag) => switch (main[tag]) {
      final num at => _directory(data, at.toInt(), endian),
      _ => const {},
    };
    return _Exif(main, below(0x8769), below(0x8825));
  }

  static const _sizes = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8};

  static Map<int, Object> _directory(ByteData data, int at, Endian endian) {
    final entries = <int, Object>{};
    if (at + 2 > data.lengthInBytes) {
      return entries;
    }
    final count = data.getUint16(at, endian);
    for (var i = 0; i < count; i++) {
      final entry = at + 2 + 12 * i;
      if (entry + 12 > data.lengthInBytes) {
        break;
      }
      final type = data.getUint16(entry + 2, endian);
      final amount = data.getUint32(entry + 4, endian);
      final each = _sizes[type];
      if (each == null || amount == 0 || amount > 1000) {
        continue;
      }
      final start = each * amount <= 4 ? entry + 8 : data.getUint32(entry + 8, endian);
      if (start + each * amount > data.lengthInBytes) {
        continue;
      }
      if (type == 2) {
        final text = utf8
            .decode(Uint8List.sublistView(data, start, start + amount), allowMalformed: true)
            .split('\u0000')
            .first
            .trim();
        if (text.isNotEmpty) {
          entries[data.getUint16(entry, endian)] = text;
        }
        continue;
      }
      num value(int at) => switch (type) {
        3 => data.getUint16(at, endian),
        4 => data.getUint32(at, endian),
        9 => data.getInt32(at, endian),
        5 => _part(data.getUint32(at, endian), data.getUint32(at + 4, endian)),
        10 => _part(data.getInt32(at, endian), data.getInt32(at + 4, endian)),
        _ => data.getUint8(at),
      };
      final values = [for (var n = 0; n < amount; n++) value(start + n * each)];
      entries[data.getUint16(entry, endian)] = amount == 1 ? values.first : values;
    }
    return entries;
  }

  static double _part(int above, int below) => below == 0 ? double.nan : above / below;

  static double? _number(Object? value) => switch (value) {
    final num number when number.isFinite && number > 0 => number.toDouble(),
    [final num number, ...] when number.isFinite && number > 0 => number.toDouble(),
    _ => null,
  };

  /// 0, 0 is how some cameras write "unknown".
  static (double, double)? placeOrNull(double? latitude, double? longitude) =>
      latitude == null ||
          longitude == null ||
          !latitude.isFinite ||
          !longitude.isFinite ||
          latitude.abs() > 90 ||
          longitude.abs() > 180 ||
          (latitude == 0 && longitude == 0)
      ? null
      : (latitude, longitude);

  double? _degrees(int tag, int side, String negative) => switch (_gps[tag]) {
    [final num degrees, final num minutes, final num seconds] =>
      (degrees + minutes / 60 + (seconds.isFinite ? seconds : 0) / 3600) * (_gps[side] == negative ? -1 : 1),
    _ => null,
  };

  DrimeDetails details(int? width, int? height, {bool rotate = true, bool? isSpatial}) {
    final turned = rotate && ((_main[0x0112] as num?) ?? 1) >= 5;
    final place = placeOrNull(_degrees(2, 1, 'S'), _degrees(4, 3, 'W'));
    String? text(Map<int, Object> from, int tag) => switch (from[tag]) {
      final String text => text,
      _ => null,
    };
    return DrimeDetails(
      width: turned ? height : width,
      height: turned ? width : height,
      make: text(_main, 0x010F),
      model: text(_main, 0x0110),
      lens: text(_photo, 0xA434),
      aperture: _number(_photo[0x829D]),
      exposure: _number(_photo[0x829A]),
      focalLength: _number(_photo[0x920A]),
      iso: _number(_photo[0x8827])?.toInt(),
      latitude: place?.$1,
      longitude: place?.$2,
      isSpatial: isSpatial,
      taken: _taken,
    );
  }

  /// Without a time zone in the file it is the one of this phone.
  DateTime? get _taken {
    final written = RegExp(r'^(\d{4}):(\d\d):(\d\d) (\d\d):(\d\d):(\d\d)').firstMatch(switch (_photo[0x9003] ??
        _photo[0x9004]) {
      final String text => text,
      _ => '',
    });
    if (written == null) {
      return null;
    }
    final parts = [for (var i = 1; i <= 6; i++) int.parse(written[i]!)];
    final [year, month, day, hour, minute, second] = parts;
    if (year < 1800 || month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59) {
      return null;
    }
    final zone = switch (_photo[0x9011]) {
      final String text => RegExp(r'^([+-])(\d\d):(\d\d)$').firstMatch(text),
      _ => null,
    };
    final date = zone == null
        ? DateTime(year, month, day, hour, minute, second)
        : DateTime.utc(
            year,
            month,
            day,
            hour,
            minute,
            second,
          ).subtract(Duration(hours: int.parse(zone[2]!), minutes: int.parse(zone[3]!)) * (zone[1] == '-' ? -1 : 1));
    return date.isAfter(DateTime.now().add(const Duration(days: 1))) ? null : date;
  }
}
