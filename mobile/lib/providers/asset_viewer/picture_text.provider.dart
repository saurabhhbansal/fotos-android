import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/picture_text.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/presentation/widgets/images/image_provider.dart';
import 'package:logging/logging.dart';

typedef ShownPicture = ({BaseAsset asset, Size size});
typedef PicturePixels = ({int width, int height, Uint8List bytes});

final pictureReaderProvider = Provider((_) => PictureReader());

/// Text and QR codes of the picture on the screen, read on this phone once it has been there for a moment
final pictureTextProvider = FutureProvider.autoDispose.family<PictureText, ShownPicture>((ref, shown) async {
  final reader = ref.watch(pictureReaderProvider);
  if (reader.known(shown.asset) case final known?) {
    return known;
  }
  var isGone = false;
  ref.onDispose(() => isGone = true);
  final asset = shown.asset;
  // (an edited picture is another one than that which was read for the search)
  final stored = asset is RemoteAsset && !asset.isEdited
      ? await ref.watch(Store.ocr.forAsset(asset.id).future)
      : const [];
  final lines = <PictureMark>[
    for (final line in stored)
      (
        text: line.text,
        corners: [
          Offset(line.x1, line.y1),
          Offset(line.x2, line.y2),
          Offset(line.x3, line.y3),
          Offset(line.x4, line.y4),
        ],
      ),
  ];
  await Future<void>.delayed(PictureReader.rest);
  return isGone ? const PictureText() : await reader.read(shown, lines.isEmpty ? null : lines, isGone: () => isGone);
});

class PictureReader {
  static const rest = Duration(milliseconds: 600);
  static const _longSide = 1920;
  static const _kept = 40;

  final _log = Logger('PictureReader');
  final Future<List<PictureMark>> Function(PicturePixels picture) _readLines;
  final Future<List<PictureMark>> Function(PicturePixels picture) _readCodes;
  final Future<PicturePixels?> Function(ShownPicture shown) _pixelsOf;

  final _known = <String, PictureText>{};

  PictureReader({
    Future<List<PictureMark>> Function(PicturePixels picture)? readLines,
    Future<List<PictureMark>> Function(PicturePixels picture)? readCodes,
    Future<PicturePixels?> Function(ShownPicture shown)? pixelsOf,
  }) : _readLines = readLines ?? DrimeService.instance.readText,
       _readCodes = readCodes ?? _codes,
       _pixelsOf = pixelsOf ?? _shownPixels;

  static String _key(BaseAsset asset) => '${asset.heroTag} ${asset.checksum} ${asset.updatedAt.millisecondsSinceEpoch}';

  PictureText? known(BaseAsset asset) => _known[_key(asset)];

  /// [lines]: they are known already.
  Future<PictureText> read(ShownPicture shown, List<PictureMark>? lines, {bool Function()? isGone}) async {
    final picture = await _pixelsOf(shown);
    if (picture == null || (isGone?.call() ?? false)) {
      return PictureText(lines: lines ?? const []);
    }
    var isWhole = true;
    Future<List<PictureMark>> attempt(Future<List<PictureMark>> Function(PicturePixels picture) read) async {
      try {
        return await read(picture);
      } catch (error) {
        _log.warning('A picture could not be read: ${error.runtimeType}');
        isWhole = false;
        return const [];
      }
    }

    final codes = await attempt(_readCodes);
    final text = PictureText(lines: lines ?? await attempt(_readLines), codes: codes);
    if (isWhole) {
      _known[_key(shown.asset)] = text;
      if (_known.length > _kept) {
        _known.remove(_known.keys.first);
      }
    }
    return text;
  }

  static Future<List<PictureMark>> _codes(PicturePixels picture) async => [
    for (final code in await SmartApi().codes(picture.bytes, picture.width, picture.height))
      (text: code.text, corners: codeCorners(code.points, picture.width, picture.height)),
  ];

  /// The corners of a code. [points] are the middles of its three marks, x and y in pixels: bottom left, top left, top
  /// right. The marks are 7 of at least 21 small squares wide.
  static List<Offset> codeCorners(List<double> points, int width, int height) {
    if (points.length < 6) {
      return const [Offset.zero, Offset(1, 0), Offset(1, 1), Offset(0, 1)];
    }
    final [bx, by, ax, ay, cx, cy, ...] = points;
    final (bottomLeft, topLeft, topRight) = (Offset(bx, by), Offset(ax, ay), Offset(cx, cy));
    final middle = (bottomLeft + topRight) / 2;
    final bottomRight = bottomLeft + topRight - topLeft;
    return [
      for (final corner in [topLeft, topRight, bottomRight, bottomLeft])
        (middle + (corner - middle) * 1.35).scale(1 / width, 1 / height),
    ];
  }

  /// What the viewer shows is at hand already, so nothing is loaded for this.
  static Future<PicturePixels?> _shownPixels(ShownPicture shown) async {
    final asset = shown.asset;
    final whole = math.max(asset.width ?? 0, asset.height ?? 0);
    final enough = whole == 0 ? 900 : math.min(900, whole);
    final done = Completer<void>();
    ui.Image? image;
    final stream = getFullImageProvider(asset, size: shown.size).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener(
      (info, _) {
        image?.dispose();
        image = info.image.clone();
        info.dispose();
        if (math.max(image!.width, image!.height) >= enough && !done.isCompleted) {
          done.complete();
        }
      },
      onError: (_, _) {
        if (!done.isCompleted) {
          done.complete();
        }
      },
    );
    stream.addListener(listener);
    try {
      await done.future.timeout(const Duration(seconds: 20), onTimeout: () {});
      final picture = image;
      return picture == null ? null : await pixels(picture);
    } finally {
      stream.removeListener(listener);
      image?.dispose();
    }
  }

  static Future<PicturePixels?> pixels(ui.Image image) async {
    final scale = math.min(1.0, _longSide / math.max(image.width, image.height));
    final width = math.max(1, (image.width * scale).round());
    final height = math.max(1, (image.height * scale).round());
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawColor(const Color(0xFFFFFFFF), BlendMode.src)
      ..drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );
    final drawing = recorder.endRecording();
    final small = await drawing.toImage(width, height);
    drawing.dispose();
    try {
      final bytes = await small.toByteData();
      return bytes == null ? null : (width: width, height: height, bytes: bytes.buffer.asUint8List());
    } finally {
      small.dispose();
    }
  }
}
