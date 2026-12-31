import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/pixels.dart';
import 'package:immich_mobile/drime/smart/smart_brain.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';

/// A direction for every [kind], the same up to [noise]
Float32List direction(int kind, {double noise = 0, int seed = 0, int length = 64}) {
  final random = Random(kind * 7919 + 1);
  final other = Random(seed + 100000);
  final vector = [for (var i = 0; i < length; i++) random.nextDouble() - 0.5 + noise * (other.nextDouble() - 0.5)];
  final size = sqrt(vector.fold(0.0, (sum, value) => sum + value * value));
  return Float32List.fromList([for (final value in vector) value / size]);
}

SeenFace seenFace(int person, {int seed = 0, double x = 0.4}) => SeenFace(
  x: x,
  y: 0.2,
  width: 0.2,
  height: 0.3,
  quality: 0.9,
  vector: direction(person, noise: 0.5, seed: seed),
);

SeenPicture seen({int kind = 1, List<SeenFace> faces = const [], List<String> text = const []}) => (
  vector: direction(kind),
  faces: faces,
  lines: [
    for (final (i, line) in text.indexed)
      (text: line, corners: [0.1, 0.1 * i, 0.9, 0.1 * i, 0.9, 0.1 * i + 0.05, 0.1, 0.1 * i + 0.05], score: 0.9),
  ],
);

/// Knows a picture by its first byte
class FakeLooker implements SmartLooker {
  final pictures = <int, SeenPicture>{};
  final sentences = <String, Float32List>{};
  final looked = <int>[];

  @override
  Future<SeenPicture?> look(Pixels picture, {required bool withFaces, List<SeenFace> known = const []}) async {
    looked.add(picture.bytes.first);
    final seen = pictures[picture.bytes.first];
    return seen == null || withFaces ? seen : (vector: seen.vector, faces: const <SeenFace>[], lines: seen.lines);
  }

  @override
  Future<Float32List?> sentence(String text) async => sentences[text] ?? direction(999);

  @override
  Future<List<SeenLine>?> read(Pixels picture) async => pictures[picture.bytes.first]?.lines;

  @override
  Future<void> close() async {}
}

class FakePhone implements SmartPhone {
  var isCharging = true;
  var isSaving = false;
  var isHot = false;
  var isOpen = true;

  /// hash of the content → first byte of the photo on this phone
  final photos = <String, int>{};
  final portraits = <List<double>?>[];

  @override
  Future<Pixels?> pixels(SmartSource source, int edge) async {
    final side = source.localId == null ? 500 : 1920;
    final bytes = Uint8List(4 * side)
      ..first = source.localId == null ? source.bytes!.first : int.parse(source.localId!);
    return Pixels(side, 1, bytes);
  }

  @override
  Future<Uint8List?> jpeg(SmartSource source, int size, {List<double>? part}) async {
    portraits.add(part);
    return Uint8List.fromList([0xFF, 0xD8, 1]);
  }

  @override
  Future<PhoneMoment> state() async =>
      (isCharging: isCharging, isSaving: isSaving, isHot: isHot, isOpen: isOpen);

  @override
  Map<String, String> localIds() => {
    ...photos.map((hash, first) => MapEntry(hash, '$first')),
    for (final photo in only) photo.checksum: photo.id,
  };

  /// Photos of All Photos that Drime does not have
  var only = <PhonePhoto>[];

  @override
  List<PhonePhoto>? onlyHere() => only;

  @override
  List<String> leftOut() => const [];
}
