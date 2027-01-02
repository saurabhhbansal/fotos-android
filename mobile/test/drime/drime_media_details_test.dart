import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_media_details.dart';
import 'package:immich_mobile/drime/drime_place_names.dart';

/// A box of a video or HEIC file
List<int> box(String type, List<int> content) => [
  ...(ByteData(4)..setUint32(0, content.length + 8)).buffer.asUint8List(),
  ...type.codeUnits,
  ...content,
];

void main() {
  Future<(DrimeDetails, int)> read(Uint8List bytes) async {
    var sent = 0;
    final details = await DrimeMediaReader(bytes.length, (from, length) async {
      final part = Uint8List.sublistView(bytes, from, min(from + length, bytes.length));
      sent += part.length;
      return part;
    }).read();
    return (details, sent);
  }

  Future<DrimeDetails> fixture(String name) async =>
      (await read(File('test/drime/fixtures/$name').readAsBytesSync())).$1;

  for (final name in ['photo.jpg', 'photo.webp', 'photo.png', 'photo.heic']) {
    test('$name: camera, place and the size as shown', () async {
      final details = await fixture(name);
      expect((details.make, details.model, details.lens), ('Samsung', 'Galaxy S25', 'Main lens'));
      expect((details.iso, details.aperture, details.exposureText), (50, 1.8, '1/125'));
      expect(details.focalLength, closeTo(6.3, 0.001));
      expect(details.latitude, closeTo(30.7046, 0.0001));
      expect(details.longitude, closeTo(76.7179, 0.0001));
      expect({details.width, details.height}, {80, 120});
      if (name != 'photo.heic') {
        expect(details.width, 80, reason: 'Exif says that it is turned');
      }
      expect(DrimeDetails.fromJson(details.toJson()).toJson(), details.toJson());
    });
  }

  test('a picture without Exif still has a size', () async {
    final details = await fixture('plain.jpg');
    expect((details.width, details.height, details.make, details.latitude), (120, 80, null, null));
  });

  test('the day it was taken, from the file or not at all', () async {
    expect((await fixture('plain.jpg')).taken, null);
    Uint8List movie(int seconds) {
      final head = ByteData(108)
        ..setUint32(4, seconds)
        ..setUint32(12, 1000)
        ..setUint32(16, 2500);
      return Uint8List.fromList([
        ...box('ftyp', 'isom0000'.codeUnits),
        ...box('moov', box('mvhd', head.buffer.asUint8List())),
      ]);
    }

    final day = DateTime.utc(2026, 7, 4, 9, 30);
    expect((await read(movie(day.difference(DateTime.utc(1904)).inSeconds))).$1.taken, day);
    expect((await read(movie(0))).$1.taken, null);
    expect((await read(movie(DateTime.utc(1970).difference(DateTime.utc(1904)).inSeconds))).$1.taken, null);
    final tiff = 'II*\u0000\u0008\u0000\u0000\u0000'.codeUnits;
    List<int> tag(int tag, int type, int count, int value) =>
        (ByteData(12)
              ..setUint16(0, tag, Endian.little)
              ..setUint16(2, type, Endian.little)
              ..setUint32(4, count, Endian.little)
              ..setUint32(8, value, Endian.little))
            .buffer
            .asUint8List();
    Uint8List picture(String date, String zone) => Uint8List.fromList([
      ...tiff, 1, 0, ...tag(0x8769, 4, 1, 26), 0, 0, 0, 0, //
      2, 0, ...tag(0x9003, 2, 20, 56), ...tag(0x9011, 2, 7, 76), 0, 0, 0, 0, //
      ...date.codeUnits, 0, ...zone.codeUnits, 0,
    ]);
    final india = (await read(picture('2026:07:04 15:00:00', '+05:30'))).$1;
    expect(india.taken, day);
    expect((await read(picture('0000:00:00 00:00:00', '+05:30'))).$1.taken, null);
  });

  /// What a motion photo has at its end
  final clip = [...box('ftyp', 'mp420000'.codeUnits), ...box('mdat', List.filled(300, 7))];

  Uint8List motionJpeg(String xmp, {List<int>? end}) {
    final segment = [...'http://ns.adobe.com/xap/1.0/'.codeUnits, 0, ...xmp.codeUnits];
    return Uint8List.fromList([
      0xFF, 0xD8, 0xFF, 0xE1, ...(ByteData(2)..setUint16(0, segment.length + 2)).buffer.asUint8List(), ...segment, //
      0xFF, 0xC0, 0, 11, 8, 0, 80, 0, 120, 1, 1, 0x11, 0, 0xFF, 0xD9, //
      ...end ?? clip,
    ]);
  }

  test('a motion photo of Android: how long the video at its end is', () async {
    final container =
        '<rdf:li><Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary" Item:Length="0"/></rdf:li>'
        '<rdf:li><Container:Item Item:Length="${clip.length}" Item:Mime="video/mp4" Item:Semantic="MotionPhoto"/></rdf:li>';
    final (motion, _) = await read(motionJpeg('<x GCamera:MotionPhoto="1">$container</x>'));
    expect((motion.clip, motion.width, motion.height), (clip.length, 120, 80));
    expect(DrimeDetails.fromJson(motion.toJson()).clip, clip.length);

    // as older cameras marked it
    expect((await read(motionJpeg('<x GCamera:MicroVideoOffset="${clip.length}"/>'))).$1.clip, clip.length);
    expect(
      (await read(motionJpeg('<GCamera:MicroVideoOffset>${clip.length}</GCamera:MicroVideoOffset>'))).$1.clip,
      clip.length,
    );
  });

  test('no video is taken for granted', () async {
    expect((await fixture('photo.jpg')).clip, 0);
    expect((await fixture('photo.heic')).clip, 0);
    expect((await fixture('photo.png')).clip, null);
    // the mark without the video, and a mark that points elsewhere
    expect((await read(motionJpeg('<x GCamera:MicroVideoOffset="${clip.length}"/>', end: []))).$1.clip, 0);
    expect((await read(motionJpeg('<x GCamera:MicroVideoOffset="${clip.length - 1}"/>'))).$1.clip, 0);
    expect((await read(motionJpeg('<x Item:Semantic="MotionPhoto" Item:Length="99999999"/>'))).$1.clip, 0);
  });

  test('a motion photo of the HEIC kind keeps its video in a box of its own', () async {
    final picture = File('test/drime/fixtures/photo.heic').readAsBytesSync();
    final (motion, _) = await read(Uint8List.fromList([...picture, ...box('mpvd', clip)]));
    expect(motion.clip, clip.length);
  });

  test('videos: length, size and place, as Android and Apple write them', () async {
    final android = await fixture('video.mp4');
    expect((android.width, android.height, android.duration), (64, 48, const Duration(milliseconds: 2500)));
    expect(android.latitude, closeTo(30.7046, 0.0001));
    expect(android.longitude, closeTo(76.7179, 0.0001));
    expect(android.frameRate, 10);
    final other = await fixture('xyz.mov');
    expect((other.latitude, other.longitude), (48.8584, 2.2945));
    final apple = await fixture('iphone.mov');
    expect((apple.make, apple.model), ('Apple', 'iPhone 17'));
    expect((apple.latitude, apple.longitude), (-33.8688, 151.2093));
  });

  test('how a video is stored, and pictures for two eyes', () async {
    Uint8List box(String type, List<int> content) => Uint8List.fromList([
      ...(ByteData(4)..setUint32(0, 8 + content.length)).buffer.asUint8List(),
      ...type.codeUnits,
      ...content,
    ]);
    Uint8List movie(String codec, List<int> inside) {
      final head = Uint8List(84);
      ByteData.sublistView(head)
        ..setUint32(40, 0x10000)
        ..setUint32(76, 1920 << 16)
        ..setUint32(80, 1080 << 16);
      final entry = box(codec, [...Uint8List(78), ...inside]);
      final table = box('stsd', [0, 0, 0, 0, 0, 0, 0, 1, ...entry]);
      final track = box('trak', [...box('tkhd', head), ...box('mdia', box('minf', box('stbl', table)))]);
      return Uint8List.fromList([...box('ftyp', 'qt  \u0000\u0000\u0000\u0000'.codeUnits), ...box('moov', track)]);
    }

    final proRes = (await read(movie('apch', const []))).$1;
    expect((proRes.width, proRes.height, proRes.codec, proRes.isSpatial), (1920, 1080, 'apch', null));
    final spatial = (await read(movie('hvc1', box('vexu', box('eyes', const []))))).$1;
    expect((spatial.codec, spatial.isSpatial), ('hvc1', true));
    expect(DrimeDetails.fromJson(spatial.toJson()).toJson(), spatial.toJson());
    // the projection of a video all round is no second eye
    expect((await read(movie('hvc1', box('vexu', box('proj', const []))))).$1.isSpatial, isNull);

    List<int> picture(String group) => [
      ...box('ftyp', 'heic\u0000\u0000\u0000\u0000'.codeUnits),
      ...box('meta', [0, 0, 0, 0, ...box('grpl', box(group, Uint8List(16)))]),
    ];
    expect((await read(Uint8List.fromList(picture('ster')))).$1.isSpatial, isTrue);
    expect((await read(Uint8List.fromList(picture('altr')))).$1.isSpatial, isNull);
    expect((await fixture('iphone.mov')).codec, hasLength(4));
  });

  test('of a large video only the beginning and the table at the end are read', () async {
    final video = File('test/drime/fixtures/video.mp4').readAsBytesSync();
    final data = ByteData.sublistView(video);
    // the content (mdat) grows by 20 MB
    var at = 0;
    while (String.fromCharCodes(video, at + 4, at + 8) != 'mdat') {
      at += data.getUint32(at);
    }
    final length = data.getUint32(at);
    final large = BytesBuilder()
      ..add(Uint8List.sublistView(video, 0, at))
      ..add((ByteData(4)..setUint32(0, length + 20000000)).buffer.asUint8List())
      ..add(Uint8List.sublistView(video, at + 4, at + length))
      ..add(Uint8List(20000000))
      ..add(Uint8List.sublistView(video, at + length));
    final (details, sent) = await read(large.takeBytes());
    expect(details.duration, const Duration(milliseconds: 2500));
    expect(sent, lessThan(200000));
  });

  test('damaged and unknown files give nothing instead of an error', () async {
    final random = Random(7);
    for (final name in ['photo.jpg', 'photo.heic', 'photo.png', 'photo.webp', 'video.mp4', 'iphone.mov']) {
      final bytes = File('test/drime/fixtures/$name').readAsBytesSync();
      for (var i = 0; i < 300; i++) {
        final damaged = Uint8List.fromList(bytes.sublist(0, 16 + random.nextInt(bytes.length - 16)));
        for (var n = 0; n < 6; n++) {
          damaged[random.nextInt(damaged.length)] = random.nextInt(256);
        }
        await read(damaged);
      }
    }
    expect((await read(Uint8List(3))).$1.toJson(), isEmpty);
    expect((await read(Uint8List(300))).$1.toJson(), isEmpty);
  });

  test('towns and countries', () {
    final names = DrimePlaceNames(File('assets/places.bin').readAsBytesSync());
    expect(names.find(30.7333, 76.7794), (city: 'Chandigarh', country: 'India'));
    expect(names.find(48.8584, 2.2945), (city: 'Paris', country: 'France'));
    expect(names.find(-33.8688, 151.2093), (city: 'Sydney', country: 'Australia'));
    expect(names.find(0, -140), isNull);
    expect(names.find(23, 12)?.city, isNull);
    for (final (latitude, longitude) in [(double.nan, 5.0), (5.0, double.infinity), (120.0, 5.0), (5.0, -181.0)]) {
      expect(names.find(latitude, longitude), isNull);
    }
  });
}
