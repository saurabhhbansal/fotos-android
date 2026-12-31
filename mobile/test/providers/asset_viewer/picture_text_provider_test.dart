import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/providers/asset_viewer/picture_text.provider.dart';

import '../../unit/factories/remote_asset_factory.dart';

void main() {
  const mark = (text: 'a', corners: [Offset.zero, Offset(1, 0), Offset(1, 1), Offset(0, 1)]);
  final asset = RemoteAssetFactory.create();
  final shown = (asset: asset, size: const Size(400, 800));

  test('lines that are known are not read again, codes are', () async {
    var lines = 0;
    var codes = 0;
    final reader = PictureReader(
      readLines: (_) async {
        lines++;
        return [mark];
      },
      readCodes: (_) async {
        codes++;
        return [mark];
      },
      pixelsOf: (_) async => (width: 1, height: 1, bytes: Uint8List(4)),
    );
    final text = await reader.read(shown, [mark, mark]);
    expect((text.lines.length, text.codes.length, lines, codes), (2, 1, 0, 1));
    expect(reader.known(asset), same(text));
    expect(reader.known(asset.copyWith(checksum: 'other')), isNull);
  });

  test('what could not be read is tried again next time', () async {
    final reader = PictureReader(
      readLines: (_) => throw StateError('no models'),
      readCodes: (_) async => [mark],
      pixelsOf: (_) async => (width: 1, height: 1, bytes: Uint8List(4)),
    );
    final text = await reader.read(shown, null);
    expect((text.lines.length, text.codes.length), (0, 1));
    expect(reader.known(asset), isNull);
  });

  test('a photo that is gone from the screen is not read', () async {
    final reader = PictureReader(
      readLines: (_) => fail('read'),
      readCodes: (_) => fail('read'),
      pixelsOf: (_) async => (width: 1, height: 1, bytes: Uint8List(4)),
    );
    expect((await reader.read(shown, null, isGone: () => true)).isEmpty, isTrue);
  });

  test('the corners of a code lie around its three marks, turned or not', () {
    final straight = PictureReader.codeCorners([20, 80, 20, 20, 80, 20], 100, 100);
    expect(straight.first.dx, lessThan(0.2));
    expect(straight[1].dx, greaterThan(0.8));
    expect(straight[2].dy, greaterThan(0.8));
    // upside down
    final turned = PictureReader.codeCorners([80, 20, 80, 80, 20, 80], 100, 100);
    expect(turned.first.dx, greaterThan(0.8));
    expect(PictureReader.codeCorners([], 100, 100), hasLength(4));
  });

  testWidgets('the picture is made smaller for reading, and keeps its colors', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xFF204060), BlendMode.src);
      final image = await recorder.endRecording().toImage(3840, 1000);
      final picture = (await PictureReader.pixels(image))!;
      image.dispose();
      expect((picture.width, picture.height, picture.bytes.length), (1920, 500, 4 * 1920 * 500));
      expect(picture.bytes.take(4), [0x20, 0x40, 0x60, 0xFF]);
    });
  });
}
