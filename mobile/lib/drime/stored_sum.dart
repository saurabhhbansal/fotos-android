import 'dart:math';

import 'package:crypto/crypto.dart';

/// The checksum S3 storage keeps of a file (its ETag): its MD5, or for one that came in parts the MD5 of all parts' MD5s
/// and how many there were ("…-128"). Made here from the file on the phone, it proves that the storage holds the same
/// bytes without loading them again. As `StoredSum` of the iPhone app.
class StoredSum {
  /// The size of the parts; 0: the file came in one piece
  final int part;

  // what the conversions end in: there is nothing to close
  // ignore: close_sinks
  final _whole = _Digests();
  // ignore: close_sinks
  final _current = _Digests();
  late final Sink<List<int>> _all = md5.startChunkedConversion(_whole);
  Sink<List<int>>? _now;
  int _filled = 0;
  int _count = 0;

  StoredSum(this.part);

  /// The size of the parts this app sends a file of [size] in
  static int ownPart(int size) => max(8 << 20, (size + 9999) ~/ 10000);

  /// What the parts of a file of [size] with this checksum can have measured: the likely ones first, a few at most.
  /// Empty: it is no such checksum.
  static List<int> parts(String tag, int size) {
    final [sum, ...rest] = tag.split('-');
    if (size <= 0 || !RegExp(r'^[0-9a-f]{32}$').hasMatch(sum)) {
      return const [];
    }
    if (rest.isEmpty) {
      return const [0];
    }
    final count = rest.length == 1 ? int.tryParse(rest.single) : null;
    if (count == null || count <= 0) {
      return const [];
    }
    const mebi = 1 << 20;
    final usual = [
      for (final n in [5, 8, 10, 16, 20, 25, 32, 50, 64, 100, 128, 256, 500, 512, 1024]) ...[n * mebi, n * 1000000],
    ];
    // (with this many parts each measures at least size / count, and less than size / (count - 1))
    final least = (size + count - 1) ~/ count;
    final first = (least + mebi - 1) ~/ mebi;
    final whole = [for (var n = first; n < first + 4; n++) n * mebi];
    return {
      ownPart(size),
      ...usual,
      ...whole,
      least,
    }.where((part) => (size + part - 1) ~/ part == count).take(6).toList();
  }

  void add(List<int> bytes) {
    if (part == 0) {
      (_now ??= md5.startChunkedConversion(_current)).add(bytes);
      return;
    }
    var at = 0;
    while (at < bytes.length) {
      final length = min(part - _filled, bytes.length - at);
      (_now ??= md5.startChunkedConversion(_current)).add(bytes.sublist(at, at + length));
      at += length;
      _filled += length;
      if (_filled == part) {
        _close();
      }
    }
  }

  void _close() {
    _now!.close();
    _all.add(_current.value!.bytes);
    _now = null;
    _filled = 0;
    _count++;
  }

  /// Ends it, and is to be asked once.
  String tag() {
    if (part == 0) {
      (_now ?? md5.startChunkedConversion(_current)).close();
      return '${_current.value}';
    }
    if (_filled > 0) {
      _close();
    }
    _all.close();
    return '${_whole.value}-$_count';
  }
}

class _Digests implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
