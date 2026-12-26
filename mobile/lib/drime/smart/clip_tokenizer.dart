import 'dart:convert';
import 'dart:typed_data';

/// Turns a sentence into the numbers CLIP's text model reads: OpenAI's `simple_tokenizer.py` (MIT), like
/// `CLIPTokenizer.swift` of the iPhone app. The merges are OpenAI's as well.
class ClipTokenizer {
  static const start = 49406;
  static const end = 49407;
  static const length = 77;

  static final _pattern = RegExp(
    r"<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d|[\p{L}]+|[\p{N}]|[^\s\p{L}\p{N}]+",
    caseSensitive: false,
    unicode: true,
  );

  final Map<(String, String), int> _ranks = {};
  final Map<String, int> _ids = {};
  final Map<int, String> _letters = {};

  ClipTokenizer(String merges) {
    bool isPrintable(int byte) => byte >= 0x21 && byte <= 0x7E || byte >= 0xA1 && byte <= 0xFF && byte != 0xAD;
    var next = 256;
    // printable bytes first: their order decides the numbers
    final order = [
      for (var byte = 0; byte < 256; byte++)
        if (isPrintable(byte)) byte,
      for (var byte = 0; byte < 256; byte++)
        if (!isPrintable(byte)) byte,
    ];
    for (final byte in order) {
      _letters[byte] = String.fromCharCode(isPrintable(byte) ? byte : next++);
    }
    var id = 0;
    void add(String piece) {
      _ids.putIfAbsent(piece, () => id);
      id++;
    }

    order.map((byte) => _letters[byte]!).forEach(add);
    order.map((byte) => '${_letters[byte]!}</w>').forEach(add);
    var rank = 0;
    for (final line in const LineSplitter().convert(merges)) {
      final parts = line.split(' ');
      if (parts.length == 2) {
        _ranks.putIfAbsent((parts[0], parts[1]), () => rank);
        rank++;
        add(parts[0] + parts[1]);
      }
    }
  }

  /// Beginning, text, end, filled up with zeros
  Int64List encode(String text) {
    final clean = text.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final ids = [start];
    for (final word in _pattern.allMatches(clean)) {
      final letters = [for (final byte in utf8.encode(word[0]!)) _letters[byte]!];
      ids.addAll(_pieces(letters).map((piece) => _ids[piece]).nonNulls);
    }
    return Int64List(length)..setAll(0, [...ids.take(length - 1), end]);
  }

  List<String> _pieces(List<String> letters) {
    var word = [...letters.take(letters.length - 1), '${letters.last}</w>'];
    while (word.length > 1) {
      (String, String)? best;
      for (var i = 0; i + 1 < word.length; i++) {
        final pair = (word[i], word[i + 1]);
        final rank = _ranks[pair];
        if (rank != null && (best == null || rank < _ranks[best]!)) {
          best = pair;
        }
      }
      if (best == null) {
        break;
      }
      final merged = <String>[];
      for (var i = 0; i < word.length; i++) {
        if (i + 1 < word.length && (word[i], word[i + 1]) == best) {
          merged.add(word[i] + word[++i]);
        } else {
          merged.add(word[i]);
        }
      }
      word = merged;
    }
    return word;
  }
}
