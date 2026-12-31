import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/clip_tokenizer.dart';
import 'package:immich_mobile/drime/smart/onnx.dart';
import 'package:immich_mobile/drime/smart/pixels.dart';

/// A face in a picture. The box is in parts of the picture's width and height, from the top left.
class SeenFace {
  final double x;
  final double y;
  final double width;
  final double height;

  /// How sure it is that this is a face, less for one turned away
  final double quality;

  /// Who it looks like: vectors of the same person point the same way. null: too small or unclear to tell.
  final Float32List? vector;

  const SeenFace({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.quality,
    this.vector,
  });
}

/// What the models say about one picture
/// A line of text: its corners from the top left one on, going round the way a clock does, as x and y from 0 to 1, and
/// how sure it is, up to 1
typedef SeenLine = ({String text, List<double> corners, double score});

typedef SeenPicture = ({Float32List vector, List<SeenFace> faces, List<SeenLine> lines});

/// Looks at pictures on this phone, with open models: CLIP for what is on a picture (the iPhone app has Apple's MobileCLIP,
/// whose license is for research only), YuNet for where the faces are, GhostFaceNet, as on the iPhone, for whose they are,
/// and PaddleOCR for text.
class SmartReader {
  final OnnxModel Function(String name) open;
  final String Function() merges;

  SmartReader({required this.open, required this.merges});

  final List<OnnxModel> _opened = [];

  OnnxModel _model(String name) {
    final model = open(name);
    _opened.add(model);
    return model;
  }

  late final _picture = _model('clip-picture');
  late final _sentence = _model('clip-text');
  late final _faces = _model('faces');
  late final _identity = _model('identity');
  late final _lines = _model('text-lines');
  late final _letters = _model('text-letters');
  late final _tokenizer = ClipTokenizer(merges());

  /// Gives the memory of the models back. Nothing can be read afterwards.
  void close() {
    for (final model in _opened) {
      model.close();
    }
    _opened.clear();
  }

  /// [withFaces]: only with a yes of the person
  SeenPicture look(Pixels picture, {required bool withFaces, List<SeenFace> known = const []}) {
    final small = picture.within(1280);
    return (
      vector: vectorOf(small),
      faces: withFaces ? facesIn(picture, known: known) : const [],
      lines: textIn(small),
    );
  }

  /// Only the text, finer than for the search
  List<SeenLine> read(Pixels picture) => textIn(picture.within(1920));

  static Float32List _unit(List<double> vector) {
    final length = sqrt(vector.fold(0.0, (sum, value) => sum + value * value));
    return Float32List.fromList(length > 0 ? [for (final value in vector) value / length] : vector);
  }

  // What it shows

  static const _clipMean = [0.48145466 * 255, 0.4578275 * 255, 0.40821073 * 255];
  static const _clipSpread = [0.26862954 * 255, 0.26130258 * 255, 0.27577711 * 255];

  Float32List vectorOf(Pixels picture) {
    const side = 224;
    final data = Float32List(3 * side * side);
    picture.middle(side).planes(data, mean: _clipMean, spread: _clipSpread);
    return _unit(_picture.run(data, const [1, 3, side, side]).first.data);
  }

  Float32List vectorOfText(String text) =>
      _unit(_sentence.run(_tokenizer.encode(text), const [1, ClipTokenizer.length]).first.data);

  // Faces

  static const _side = 640;
  static const _sure = 0.7;
  static const _surer = 0.8;

  /// Below this length of the raw vector a face is too blurred, small or covered to say who it is (`FaceModel.swift`).
  static const _clear = 48.0;

  /// The place of the eyes, the nose and the corners of the mouth in the 112 × 112 pixels the model wants
  static const _template = <Point2>[
    (x: 38.2946, y: 51.6963),
    (x: 73.5318, y: 51.5014),
    (x: 56.0252, y: 71.7366),
    (x: 41.5493, y: 92.3655),
    (x: 70.7299, y: 92.2041),
  ];

  /// [known]: faces of this picture that are somebody's
  List<SeenFace> facesIn(Pixels picture, {List<SeenFace> known = const []}) {
    final (w, h) = (picture.width.toDouble(), picture.height.toDouble());
    final found = _detect(picture, 0, 0, w, h);
    // People at the back of a group are twice as big in a part of the picture. Where nobody was found they may all stand
    // far away; then only what is surely a face counts.
    final isEmpty = found.isEmpty;
    if (max(w, h) >= 1200 && (isEmpty || found.length >= 3 || found.any((face) => face.width < 0.06 * w))) {
      const share = 0.6;
      for (final left in [0.0, (1 - share) * w]) {
        for (final top in [0.0, (1 - share) * h]) {
          for (final face in _detect(picture, left, top, share * w, share * h)) {
            // one cut by the edge is whole in the next part
            final isCut =
                (face.x < left + 0.01 * w && left > 0) ||
                (face.y < top + 0.01 * h && top > 0) ||
                (face.x + face.width > left + (share - 0.01) * w && left == 0) ||
                (face.y + face.height > top + (share - 0.01) * h && top == 0);
            if (!isCut && (!isEmpty || face.score >= _surer) && !found.any((other) => other.overlaps(face))) {
              found.add(face);
            }
          }
        }
      }
    }
    for (final face in known) {
      final (x, y, width, height) = (face.x * w, face.y * h, face.width * w, face.height * h);
      final there = _Face(x, y, width, height, 0, const []);
      if (found.any((other) => other.overlaps(there))) {
        continue;
      }
      final left = max(0.0, x - width);
      final top = max(0.0, y - height);
      final near = _detect(
        picture,
        left,
        top,
        min(w, x + 2 * width) - left,
        min(h, y + 2 * height) - top,
      ).where((other) => other.overlaps(there)).firstOrNull;
      if (near != null) {
        found.add(near);
      }
    }
    return [for (final face in found.where((face) => face.width >= 16)) _identify(picture, face)];
  }

  List<_Face> _detect(Pixels picture, double left, double top, double across, double down) {
    final scale = _side / max(across, down);
    final (w, h) = (min(_side, (across * scale).round()), min(_side, (down * scale).round()));
    final small = picture.scaled(w, h, left: left, top: top, across: across, down: down);
    final data = Float32List(3 * _side * _side);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final from = 4 * (y * w + x);
        final to = y * _side + x;
        // blue first
        data[to] = small.bytes[from + 2].toDouble();
        data[to + _side * _side] = small.bytes[from + 1].toDouble();
        data[to + 2 * _side * _side] = small.bytes[from].toDouble();
      }
    }
    final results = _faces.run(data, const [1, 3, _side, _side]);
    final faces = <_Face>[];
    for (final (level, step) in const [8, 16, 32].indexed) {
      final [seen, there, box, points] = [for (var kind = 0; kind < 4; kind++) results[3 * kind + level].data];
      final columns = _side ~/ step;
      for (var i = 0; i < seen.length; i++) {
        final score = sqrt(seen[i].clamp(0, 1) * there[i].clamp(0, 1));
        if (score < _sure) {
          continue;
        }
        final column = i % columns;
        final row = i ~/ columns;
        final width = exp(box[4 * i + 2]) * step;
        final height = exp(box[4 * i + 3]) * step;
        faces.add(
          _Face(
            left + ((column + box[4 * i]) * step - width / 2) / scale,
            top + ((row + box[4 * i + 1]) * step - height / 2) / scale,
            width / scale,
            height / scale,
            score,
            [
              for (var n = 0; n < 5; n++)
                (
                  x: left + (points[10 * i + 2 * n] + column) * step / scale,
                  y: top + (points[10 * i + 2 * n + 1] + row) * step / scale,
                ),
            ],
          ),
        );
      }
    }
    faces.sort((a, b) => b.score.compareTo(a.score));
    final kept = <_Face>[];
    for (final face in faces) {
      if (!kept.any((other) => other.overlaps(face))) {
        kept.add(face);
      }
    }
    return kept;
  }

  SeenFace _identify(Pixels picture, _Face face) {
    // the nose of somebody looking to the side is near one of the eyes
    final [eye, other, nose, _, _] = face.points;
    final middle = (eye.x + other.x) / 2;
    final apart = max(1, (other.x - eye.x).abs());
    final turned = ((nose.x - middle) / apart).abs();
    final quality = face.score * (turned > 0.6 ? 0.3 : (turned > 0.35 ? 0.85 : 1));
    Float32List? vector;
    if (quality >= 0.5 && face.width >= 20) {
      const side = 112;
      // a face much larger than that loses its fine lines first, so that they don't become jagged
      final scale = min(1.0, 2 * side / max(face.width, face.height));
      final margin = 0.4 * max(face.width, face.height);
      final left = max(0.0, face.x - margin);
      final top = max(0.0, face.y - margin);
      final across = min(picture.width.toDouble(), face.x + face.width + margin) - left;
      final down = min(picture.height.toDouble(), face.y + face.height + margin) - top;
      if (across >= 8 && down >= 8) {
        final (w, h) = (max(8, (across * scale).round()), max(8, (down * scale).round()));
        final near = picture.scaled(w, h, left: left, top: top, across: across, down: down);
        final from = _onto([
          for (final point in face.points) (x: (point.x - left) * w / across, y: (point.y - top) * h / down),
        ]);
        final data = Float32List(3 * side * side);
        near.sampled(side, side, from).planes(data);
        final raw = _identity.run(data, const [1, 3, side, side]).first.data;
        if (sqrt(raw.fold(0.0, (sum, value) => sum + value * value)) >= _clear) {
          vector = _unit(raw);
        }
      }
    }
    return SeenFace(
      x: face.x / picture.width,
      y: face.y / picture.height,
      width: face.width / picture.width,
      height: face.height / picture.height,
      quality: quality,
      vector: vector,
    );
  }

  /// Turns, scales and moves the [_template] onto [points], as closely as possible.
  static Point2 Function(double x, double y) _onto(List<Point2> points) {
    Point2 middle(List<Point2> all) =>
        (x: all.fold(0.0, (s, p) => s + p.x) / all.length, y: all.fold(0.0, (s, p) => s + p.y) / all.length);
    final from = middle(points);
    final to = middle(_template);
    var along = 0.0;
    var across = 0.0;
    var size = 0.0;
    for (final (i, point) in points.indexed) {
      final sx = point.x - from.x;
      final sy = point.y - from.y;
      final dx = _template[i].x - to.x;
      final dy = _template[i].y - to.y;
      along += sx * dx + sy * dy;
      across += sx * dy - sy * dx;
      size += sx * sx + sy * sy;
    }
    final a = along / size;
    final b = across / size;
    final length = a * a + b * b;
    return (x, y) {
      final dx = x - to.x;
      final dy = y - to.y;
      return (x: from.x + (a * dx + b * dy) / length, y: from.y + (a * dy - b * dx) / length);
    };
  }

  // Text

  static const _mean = [0.406 * 255, 0.456 * 255, 0.485 * 255];
  static const _spread = [0.225 * 255, 0.224 * 255, 0.229 * 255];

  List<SeenLine> textIn(Pixels picture) {
    final small = picture.within(960, step: 32);
    final (w, h) = (small.width, small.height);
    final data = Float32List(3 * w * h);
    small.planes(data, mean: _mean, spread: _spread, isBlueFirst: true);
    final map = _lines.run(data, [1, 3, h, w]).first.data;
    final (sx, sy) = (picture.width / w, picture.height / h);
    final lines = _TextLine.find(map, w, h)..sort(_TextLine.inReadingOrder);
    final read = <SeenLine>[];
    for (final line in lines.take(200)) {
      if (_read(picture, line, sx, sy) case (final text, final score) when text.isNotEmpty) {
        final corners = [
          for (final point in line.corners) ...[point.x / w, point.y / h],
        ];
        read.add((text: text, corners: corners, score: score));
      }
    }
    return read;
  }

  (String, double) _read(Pixels picture, _TextLine line, double sx, double sy) {
    Point2 real(Point2 point) => (x: point.x * sx, y: point.y * sy);
    final [a, b, _, d] = line.corners.map(real).toList();
    final across = _distance(a, b);
    final down = _distance(a, d);
    const high = 48;
    final wide = (high * across / max(1, down)).ceil().clamp(16, 2400);
    // steps of eight, so that similar lines need the same memory
    final width = (wide / 8).ceil() * 8;
    final strip = picture.sampled(wide, high, (x, y) {
      final (u, v) = (x / wide, y / high);
      return (x: a.x + (b.x - a.x) * u + (d.x - a.x) * v, y: a.y + (b.y - a.y) * u + (d.y - a.y) * v);
    });
    final data = Float32List(3 * high * width);
    for (var plane = 0; plane < 3; plane++) {
      for (var y = 0; y < high; y++) {
        for (var x = 0; x < wide; x++) {
          data[(plane * high + y) * width + x] = strip.bytes[4 * (y * wide + x) + 2 - plane] / 127.5 - 1;
        }
      }
    }
    final (data: scores, :shape) = _letters.run(data, [1, 3, high, width]).first;
    final [_, steps, kinds] = shape;
    final text = StringBuffer();
    var before = 0;
    var count = 0;
    var sum = 0.0;
    for (var step = 0; step < steps; step++) {
      var best = 0;
      for (var kind = 1; kind < kinds; kind++) {
        if (scores[step * kinds + kind] > scores[step * kinds + best]) {
          best = kind;
        }
      }
      if (best != 0 && best != before) {
        text.write(best <= alphabet.length ? alphabet[best - 1] : ' ');
        sum += scores[step * kinds + best];
        count++;
      }
      before = best;
    }
    final score = count == 0 ? 0.0 : min(1.0, sum / count);
    return (score >= 0.6 ? text.toString().trim() : '', score);
  }

  /// The letters of PaddleOCR's English model, in its order; a space comes after them.
  static final alphabet = [
    for (var code = 0x30; code <= 0x7E; code++) String.fromCharCode(code),
    for (var code = 0x21; code <= 0x2F; code++) String.fromCharCode(code),
  ];
}

double _distance(Point2 a, Point2 b) => sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y));

class _Face {
  final double x;
  final double y;
  final double width;
  final double height;
  final double score;

  /// Eye, eye, nose and the corners of the mouth, from the left of the picture to its right
  final List<Point2> points;

  const _Face(this.x, this.y, this.width, this.height, this.score, this.points);

  bool overlaps(_Face other) {
    final across = min(x + width, other.x + other.width) - max(x, other.x);
    final down = min(y + height, other.y + other.height) - max(y, other.y);
    if (across <= 0 || down <= 0) {
      return false;
    }
    final both = across * down;
    final mine = width * height;
    final theirs = other.width * other.height;
    return both / (mine + theirs - both) >= 0.3 || both >= 0.6 * min(mine, theirs);
  }
}

/// A line of text on a map that says for every pixel how likely it belongs to one
class _TextLine {
  /// Top left, top right, bottom right, bottom left, as it is read
  final List<Point2> corners;

  const _TextLine(this.corners);

  static int inReadingOrder(_TextLine a, _TextLine b) {
    final (p, q) = (a.corners.first, b.corners.first);
    return (p.y - q.y).abs() < 8 ? p.x.compareTo(q.x) : p.y.compareTo(q.y);
  }

  static List<_TextLine> find(Float32List map, int width, int height) {
    final seen = Uint8List(width * height);
    final lines = <_TextLine>[];
    final stack = <int>[];
    for (var start = 0; start < map.length; start++) {
      if (seen[start] != 0 || map[start] <= 0.3) {
        continue;
      }
      // everything connected to it; of each row only the ends matter for the outline
      final left = <int, int>{};
      final right = <int, int>{};
      var count = 0;
      var sum = 0.0;
      seen[start] = 1;
      stack.add(start);
      while (stack.isNotEmpty) {
        final at = stack.removeLast();
        final x = at % width;
        final y = at ~/ width;
        count++;
        sum += map[at];
        left[y] = min(left[y] ?? x, x);
        right[y] = max(right[y] ?? x, x);
        for (var ny = max(0, y - 1); ny <= min(height - 1, y + 1); ny++) {
          for (var nx = max(0, x - 1); nx <= min(width - 1, x + 1); nx++) {
            final next = ny * width + nx;
            if (seen[next] == 0 && map[next] > 0.3) {
              seen[next] = 1;
              stack.add(next);
            }
          }
        }
      }
      if (count < 12 || sum / count < 0.5) {
        continue;
      }
      final corners = _around([
        for (final MapEntry(key: y, value: x) in left.entries) ...[
          (x: x.toDouble(), y: y.toDouble()),
          (x: x.toDouble(), y: y + 1.0),
        ],
        for (final MapEntry(key: y, value: x) in right.entries) ...[
          (x: x + 1.0, y: y.toDouble()),
          (x: x + 1.0, y: y + 1.0),
        ],
      ]);
      if (corners != null) {
        lines.add(_TextLine(corners));
      }
    }
    return lines;
  }

  /// The smallest rectangle around the points, a little larger, since the map shows only the core of a line
  static List<Point2>? _around(List<Point2> points) {
    final hull = _hull(points);
    if (hull.length < 3) {
      return null;
    }
    ({double area, double angle, double left, double right, double top, double bottom})? best;
    for (var i = 0; i < hull.length; i++) {
      final a = hull[i];
      final b = hull[(i + 1) % hull.length];
      final angle = atan2(b.y - a.y, b.x - a.x);
      final (c, s) = (cos(angle), sin(angle));
      var left = double.infinity;
      var right = -double.infinity;
      var top = double.infinity;
      var bottom = -double.infinity;
      for (final point in hull) {
        final along = point.x * c + point.y * s;
        final across = point.y * c - point.x * s;
        left = min(left, along);
        right = max(right, along);
        top = min(top, across);
        bottom = max(bottom, across);
      }
      final area = (right - left) * (bottom - top);
      if (best == null || area < best.area) {
        best = (area: area, angle: angle, left: left, right: right, top: top, bottom: bottom);
      }
    }
    var (:area, :angle, :left, :right, :top, :bottom) = best!;
    if (min(right - left, bottom - top) < 3) {
      return null;
    }
    final more = 1.6 * area / (2 * (right - left + bottom - top));
    left -= more;
    right += more;
    top -= more;
    bottom += more;
    final (c, s) = (cos(angle), sin(angle));
    Point2 back(double along, double across) => (x: along * c - across * s, y: along * s + across * c);
    var corners = [back(left, top), back(right, top), back(right, bottom), back(left, bottom)];
    // from the corner nearest to the top left, going round the way a clock does
    var first = 0;
    for (var i = 1; i < 4; i++) {
      if (corners[i].x + corners[i].y < corners[first].x + corners[first].y) {
        first = i;
      }
    }
    corners = [for (var i = 0; i < 4; i++) corners[(first + i) % 4]];
    // clearly higher than wide: it runs upwards or downwards
    if (_distance(corners[0], corners[3]) > 1.5 * _distance(corners[0], corners[1])) {
      corners = [corners[3], corners[0], corners[1], corners[2]];
    }
    return corners;
  }

  static List<Point2> _hull(List<Point2> points) {
    points.sort((a, b) => a.x != b.x ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
    double turn(Point2 a, Point2 b, Point2 c) => (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    List<Point2> half(Iterable<Point2> points) {
      final chain = <Point2>[];
      for (final point in points) {
        while (chain.length >= 2 && turn(chain[chain.length - 2], chain.last, point) <= 0) {
          chain.removeLast();
        }
        chain.add(point);
      }
      return chain..removeLast();
    }

    return [...half(points), ...half(points.reversed)];
  }
}
