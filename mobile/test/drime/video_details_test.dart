import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_media_details.dart';
import 'package:immich_mobile/drime/video_details.dart';

void main() {
  late Directory directory;

  setUp(() async => directory = await Directory.systemTemp.createTemp('video'));
  tearDown(() => directory.delete(recursive: true));

  Future<DrimeDetails> read(Uint8List bytes) => DrimeMediaReader(
    bytes.length,
    (from, length) async => Uint8List.sublistView(bytes, from, min(from + length, bytes.length)),
  ).read();

  List<int> box(String type, List<int> data) => [
    ...(ByteData(4)..setUint32(0, data.length + 8)).buffer.asUint8List(),
    ...latin1.encode(type),
    ...data,
  ];
  List<int> numbers(List<int> values) {
    final data = ByteData(4 * values.length);
    for (final (index, value) in values.indexed) {
      data.setUint32(4 * index, value);
    }
    return data.buffer.asUint8List();
  }

  Future<File> write(List<int> bytes) => File('${directory.path}/video.mp4').writeAsBytes(bytes);

  for (final name in ['video.mp4', 'xyz.mov', 'iphone.mov']) {
    test('$name: the place goes, the rest stays', () async {
      final before = File('test/drime/fixtures/$name').readAsBytesSync();
      final old = await read(before);
      expect(old.latitude, isNotNull);
      final file = await write(before);
      expect(await VideoDetails.remove(file, location: false, captions: true), isTrue);
      final after = file.readAsBytesSync();
      final now = await read(after);
      expect((now.latitude, now.longitude), (null, null));
      expect((now.width, now.height, now.duration, now.codec), (old.width, old.height, old.duration, old.codec));
      expect(after.length, before.length);
      final text = latin1.decode(after);
      expect(text.contains('+30.7'), isFalse);
    });
  }

  /// A video whose camera also wrote down the way, in samples between those of the pictures
  List<int> withWay({List<int> notes = const [], List<int> rest = const []}) {
    const way = 'WAY+30.7046+076.7179';
    List<int> track(String kind, List<int> tables) => box('trak', [
      ...box('tkhd', List.filled(84, 0)),
      ...box('mdia', [
        ...box('hdlr', [...List.filled(8, 0), ...latin1.encode(kind), ...List.filled(13, 0)]),
        ...box('minf', box('stbl', tables)),
      ]),
      ...notes,
    ]);
    List<int> movie(int data) => box('moov', [
      ...box('mvhd', List.filled(100, 0)),
      ...track('vide', const []),
      ...track('camm', [
        ...box('stsz', numbers([0, 0, 3, 10, 10, 20])),
        ...box('stsc', numbers([0, 2, 1, 2, 1, 2, 1, 1])),
        ...box('stco', numbers([0, 2, data + 7, data + 34])),
      ]),
      ...notes,
    ]);
    final top = box('ftyp', latin1.encode('isom0000'));
    final data = top.length + movie(0).length + 8;
    return [...top, ...movie(data), ...box('mdat', latin1.encode('PICTURE${way}PICTURE${way}PICTURE')), ...rest];
  }

  test('a track with the way that was taken goes, and what hangs on to the end', () async {
    final bytes = withWay(rest: [...box('uuid', latin1.encode('+30.7046')), ...latin1.encode('SEFT +30.7046')]);
    final file = await write(bytes);
    expect(await VideoDetails.remove(file, location: false, captions: true), isTrue);
    final text = latin1.decode(file.readAsBytesSync());
    expect(text.contains('30.7046'), isFalse);
    expect(text.contains('camm'), isFalse);
    expect('PICTURE'.allMatches(text), hasLength(3));
  });

  test('captions go without the place, and the place without captions', () async {
    final notes = box('udta', [...box('©xyz', latin1.encode('+30.7046')), ...box('©des', latin1.encode('By the sea'))]);
    Future<String> left({required bool location, required bool captions}) async {
      final file = await write(withWay(notes: notes));
      expect(await VideoDetails.remove(file, location: location, captions: captions), isTrue);
      return latin1.decode(file.readAsBytesSync());
    }

    final placed = await left(location: true, captions: false);
    expect((placed.contains('+30.7046'), placed.contains('By the sea')), (true, false));
    final told = await left(location: false, captions: true);
    expect((told.contains('30.7046'), told.contains('By the sea')), (false, true));
    final bare = await left(location: false, captions: false);
    expect((bare.contains('30.7046'), bare.contains('By the sea')), (false, false));
  });

  test('a file nobody can look through is refused', () async {
    expect(
      await VideoDetails.remove(await write(latin1.encode('RIFF....AVI LIST')), location: false, captions: true),
      isFalse,
    );
    final bytes = withWay();
    expect(await VideoDetails.remove(await write(bytes.sublist(0, 300)), location: false, captions: true), isFalse);
  });
}
