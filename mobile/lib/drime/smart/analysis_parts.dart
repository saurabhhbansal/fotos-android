import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// The analysis of each device in parts of its own in Drime, as `docs/devices-format.md` of the iPhone app says in section 4
/// (`AnalysisParts.swift`, `AnalysisFile.swift`): names, order, what was sent already, and how parts are put together.
abstract final class AnalysisParts {
  static const _prefix = 'analysis-v2-';
  static const _ending = '.deflate';

  /// What iPhones wrote before there were parts. It is packed in a way only Apple's devices read, and never written here.
  static const _older = 'analysis-v1';

  /// So many parts, then one again that holds everything
  static const most = 20;

  /// The model of this app's picture vectors: CLIP ViT-B/32 of LAION. Those of other models can't be compared with them.
  static const clipModel = 'clip-vit-b32-laion2b';

  /// The model of the vectors of faces, the same as on the iPhone
  static const faceModel = 'ghostface1';

  static String name(String device, int part) => '$_prefix$device-${'$part'.padLeft(4, '0')}$_ending';

  static bool isOlder(String name) => name.startsWith(_older);

  /// Device and number of a part by its name, also with the " (1)" Drime adds to a name that is taken
  static ({String device, int part})? parse(String name) {
    final match = RegExp(
      '^${RegExp.escape(_prefix)}(.+)-([0-9]+)(?: \\([0-9]+\\))?${RegExp.escape(_ending)}\$',
    ).firstMatch(name);
    return match == null ? null : (device: match[1]!, part: int.parse(match[2]!));
  }

  static List<int> pack(Map<String, dynamic> part) => ZLibEncoder(raw: true).convert(utf8.encode(jsonEncode(part)));

  /// null: not such a part
  static Map<String, dynamic>? unpack(List<int> bytes) {
    try {
      final json = jsonDecode(utf8.decode(ZLibDecoder(raw: true).convert(bytes)));
      return json is Map<String, dynamic> && json['items'] is Map ? json : null;
    } on Exception {
      return null;
    }
  }

  static bool hasPeople(Map<String, dynamic> part) =>
      (part['people'] as List?)?.isNotEmpty == true || (part['faces'] as Map?)?.isNotEmpty == true;

  static Map<String, dynamic> _withoutFaces(Object? item) => {...item! as Map<String, dynamic>, 'faces': 0}
    ..remove('facePass')
    ..remove('faceEdge');

  /// null: it says nothing about people
  static Map<String, dynamic>? withoutPeople(Map<String, dynamic> part) {
    final items = (part['items'] as Map).cast<String, dynamic>();
    final isTold =
        part['people'] != null ||
        part['faces'] != null ||
        items.values.any((item) => item['faces'] != 0 || item['facePass'] != null || item['faceEdge'] != null);
    return isTold
        ? ({
              ...part,
              'items': items.map((sha, item) => MapEntry(sha, _withoutFaces(item))),
              if (part['finds'] case final List finds) 'finds': finds.where((find) => find != 'faces').toList(),
            }
            ..remove('people')
            ..remove('faces'))
        : null;
  }

  /// Adds the [next] part of the same device to [sum]: what it says counts, about people only if it says anything about them.
  static void add(Map<String, dynamic> sum, Map<String, dynamic> next) {
    Map<String, dynamic> map(Map<String, dynamic> part, String key) =>
        (part[key] as Map?)?.cast() ?? <String, dynamic>{};
    final tells = next['people'] != null;
    final items = {...map(sum, 'items')};
    map(next, 'items').forEach((sha, item) {
      final old = items[sha];
      items[sha] = tells || old == null
          ? item
          : {
              ..._withoutFaces(item),
              'faces': old['faces'],
              for (final key in ['facePass', 'faceEdge'])
                if (old[key] != null) key: old[key],
            };
    });
    sum['items'] = items;
    sum['clip'] = {...map(sum, 'clip'), ...map(next, 'clip')};
    if (!tells) {
      return;
    }
    final faces = {...map(sum, 'faces')};
    // looked at again, and nobody is in it any more
    map(next, 'items').keys.forEach(faces.remove);
    sum['faces'] = faces..addAll(map(next, 'faces'));
    // the new list is whole, but faces of photos that are gone from the device may belong to somebody only the old one knows
    final people = [...next['people'] as List];
    final named = {for (final person in people) person['id']};
    final used = {
      for (final list in faces.values)
        for (final face in list as List) face['p'],
    };
    sum['people'] = [
      ...people,
      for (final person in sum['people'] as List? ?? const [])
        if (!named.contains(person['id']) && used.contains(person['id'])) person,
    ];
  }

  // Vectors

  /// A picture's: its scale as a 32-bit float in front, then one byte a number
  static String packPicture(Int8List vector) {
    final length = sqrt(vector.fold(0, (sum, value) => sum + value * value));
    final bytes = Uint8List(4 + vector.length)..setAll(4, Uint8List.sublistView(vector));
    ByteData.sublistView(bytes).setFloat32(0, length == 0 ? 0 : 1 / length, Endian.little);
    return base64Encode(bytes);
  }

  static Int8List? unpackPicture(Object? text) {
    final bytes = _bytes(text);
    return bytes == null || bytes.length <= 4 ? null : Int8List.fromList(Int8List.sublistView(bytes, 4));
  }

  static Int8List? unpackFace(Object? text) => switch (_bytes(text)) {
    final bytes? when bytes.isNotEmpty => Int8List.sublistView(bytes),
    _ => null,
  };

  static Uint8List? _bytes(Object? text) {
    try {
      return text is String ? base64Decode(text) : null;
    } on FormatException {
      return null;
    }
  }

  // Hashes: Drime and the parts have them as 64 digits, the app as base64

  static String toHex(String checksum) =>
      base64Decode(checksum).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  /// Times of people are in seconds since 2001 there.
  static const _since2001 = 978307200;

  static double toApple(DateTime time) => time.millisecondsSinceEpoch / 1000 - _since2001;

  static DateTime fromApple(Object? time) =>
      DateTime.fromMillisecondsSinceEpoch((((time is num ? time : 0) + _since2001) * 1000).round(), isUtc: true);
}

/// What this device has sent. Without it, or when Drime no longer has those parts, the next one holds everything.
class SentParts {
  final String device;

  /// Number of the last part, and how many there are since the last one with everything
  final int part;
  final int count;

  /// The files in Drime
  final List<int> entries;

  /// SHA-256 → what was sent about it: "text and picture vector:faces", as digests
  final Map<String, String> items;
  final String? people;

  const SentParts({
    required this.device,
    required this.part,
    required this.count,
    required this.entries,
    required this.items,
    this.people,
  });

  SentParts.fromJson(Map<String, dynamic> json)
    : device = json['device'] as String,
      part = json['part'] as int,
      count = json['count'] as int,
      entries = (json['entries'] as List).cast(),
      items = (json['items'] as Map).cast(),
      people = json['people'] as String?;

  Map<String, Object?> toJson() => {
    'device': device,
    'part': part,
    'count': count,
    'entries': entries,
    'items': items,
    'people': people,
  };

  /// Whether the next part has to hold everything
  static bool isFull(SentParts? sent, String device, Set<int> there) =>
      sent == null ||
      sent.device != device ||
      sent.count < 1 ||
      sent.count >= AnalysisParts.most ||
      !there.containsAll(sent.entries);
}

/// Which photos every file of the others knows, by the first digits of their SHA-256: a photo that turns up later is found
/// without loading every file every day.
class ReadParts {
  final Map<String, Set<String>> files;

  ReadParts([Map<String, Set<String>>? files]) : files = files ?? {};

  ReadParts.fromJson(Map<String, dynamic> json)
    : files = json.map((entry, shas) => MapEntry(entry, (shas as List).cast<String>().toSet()));

  Map<String, Object?> toJson() => files.map((entry, shas) => MapEntry(entry, shas.toList()));

  static String short(String sha) => sha.substring(0, min(12, sha.length));

  bool isDue(int entry, Set<String> wanted) => files['$entry']?.any(wanted.contains) ?? true;

  void done(int entry, Iterable<String> shas) => files['$entry'] = shas.map(short).toSet();

  void keepOnly(Iterable<int> entries) {
    final there = entries.map((entry) => '$entry').toSet();
    files.removeWhere((entry, _) => !there.contains(entry));
  }
}
