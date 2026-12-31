import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/smart/clip_tokenizer.dart';
import 'package:immich_mobile/drime/smart/onnx.dart';
import 'package:immich_mobile/drime/smart/pixels.dart';
import 'package:immich_mobile/drime/smart/smart_models.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';

/// Needs the models (`scripts/models.py`) and, in ONNXRUNTIME, ONNX Runtime's library for this machine.
void main() {
  const fixtures = 'test/drime/fixtures/smart';
  final library = Platform.environment['ONNXRUNTIME'];
  final hasModels = library != null && File('android/app/src/main/assets/models/clip-picture.onnx').existsSync();

  Future<Pixels> picture(String name) async {
    final codec = await ui.instantiateImageCodec(File('$fixtures/$name.jpg').readAsBytesSync());
    final image = (await codec.getNextFrame()).image;
    final bytes = await image.toByteData();
    return Pixels(image.width, image.height, Uint8List.sublistView(bytes!));
  }

  double alike(List<double> a, List<double> b) {
    var sum = 0.0;
    for (var i = 0; i < a.length; i++) {
      sum += a[i] * b[i];
    }
    return sum;
  }

  test('a sentence becomes the same numbers as in the original', () {
    final tokenizer = ClipTokenizer(File('android/app/src/main/assets/models/clip.merges').readAsStringSync());
    final known = jsonDecode(File('$fixtures/tokens.json').readAsStringSync()) as Map<String, dynamic>;
    for (final MapEntry(key: text, value: ids) in known.entries) {
      expect(tokenizer.encode(text), ids, reason: text);
    }
  }, skip: !File('android/app/src/main/assets/models/clip.merges').existsSync());

  test('scaling keeps colours and edges in place', () {
    final bytes = Uint8List(4 * 100 * 60);
    for (var y = 0; y < 60; y++) {
      for (var x = 0; x < 100; x++) {
        bytes.setAll(4 * (y * 100 + x), [x < 50 ? 200 : 0, y < 30 ? 100 : 0, 50, 255]);
      }
    }
    final small = Pixels(100, 60, bytes).scaled(10, 6);
    expect(small.bytes.sublist(0, 4), [200, 100, 50, 255]);
    expect(small.bytes.sublist(4 * 59), [0, 0, 50, 255]);
    expect(Pixels(100, 60, bytes).middle(20).bytes.sublist(4 * 19, 4 * 20), [0, 100, 50, 255]);
  });

  group('the models', () {
    late SmartReader reader;

    setUpAll(() {
      final onnx = Onnx(DynamicLibrary.open(library!));
      reader = SmartReader(
        open: (name) {
          final file = File('android/app/src/main/assets/models/$name.onnx');
          return openSmartModel(onnx, (path: file.path, offset: 0, length: file.lengthSync()), name, threads: 4);
        },
        merges: () => File('android/app/src/main/assets/models/clip.merges').readAsStringSync(),
      );
    });

    test('find the picture a sentence describes', () async {
      final names = ['cat', 'coffee', 'astronaut', 'rocket', 'receipt'];
      final pictures = {for (final name in names) name: reader.vectorOf(await picture(name))};
      for (final (text, wanted) in [
        ('a cat', 'cat'),
        ('a cup of coffee', 'coffee'),
        ('an astronaut', 'astronaut'),
        ('a rocket launch at night', 'rocket'),
        ('a receipt', 'receipt'),
      ]) {
        final sentence = reader.vectorOfText('a photo of $text');
        final scores = {for (final name in names) name: alike(sentence, pictures[name]!)};
        final best = names.reduce((a, b) => scores[a]! > scores[b]! ? a : b);
        expect(best, wanted, reason: '$text: $scores');
        expect(scores[wanted], greaterThan(0.2), reason: text);
        for (final other in names.where((name) => name != wanted)) {
          expect(scores[other], lessThan(0.2), reason: '$text: $other');
        }
      }
    });

    test('know a person again and tell two apart', () async {
      Future<List<SeenFace>> faces(String name) async => reader.facesIn(await picture(name));
      final [a] = await faces('obama');
      final [b] = await faces('obama2');
      final [c] = await faces('biden');
      final two = await faces('two-people');
      expect(two, hasLength(2));
      expect(a.x + a.width / 2, closeTo(0.5, 0.15));
      final same = alike(a.vector!, b.vector!);
      final other = alike(a.vector!, c.vector!);
      printOnFailure('same $same, other $other');
      expect(same, greaterThan(0.45));
      expect(other, lessThan(0.2));
      two.sort((p, q) => alike(q.vector!, a.vector!).compareTo(alike(p.vector!, a.vector!)));
      expect(alike(two.first.vector!, a.vector!), greaterThan(0.4));
      expect(alike(two.last.vector!, a.vector!), lessThan(0.2));
      expect(alike(two.last.vector!, c.vector!), greaterThan(0.4));
      expect(await faces('coffee'), isEmpty);
      expect(await faces('cat'), isEmpty);
    });

    for (final name in ['receipt', 'tilted', 'side']) {
      test('read text ($name)', () async {
        final lines = reader.textIn(await picture(name));
        final text = lines.map((line) => line.text).join('\n');
        expect(lines.expand((line) => line.corners), everyElement(inInclusiveRange(-0.05, 1.05)));
        for (final line in ['HOTEL SUNRISE', '4471', '184.50', 'Thank you for your stay']) {
          expect(text, contains(line));
        }
      });
    }

    test('read nothing where there is no text', () async {
      expect(reader.textIn(await picture('cat')), isEmpty);
    });

    test('are quick enough', () async {
      final large = await picture('two-people');
      final watch = Stopwatch()..start();
      reader.look(large, withFaces: true);
      printOnFailure('${watch.elapsedMilliseconds} ms');
      expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
    });
  }, skip: hasModels ? false : 'no models here');
}
