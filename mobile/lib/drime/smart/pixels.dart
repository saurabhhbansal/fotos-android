import 'dart:math';
import 'dart:typed_data';

typedef Point2 = ({double x, double y});

/// A picture as red, green, blue and alpha, one byte each, already turned the way it is seen
class Pixels {
  final int width;
  final int height;
  final Uint8List bytes;

  /// Whether there is a QR code on it; null if nobody looked
  final bool? hasCode;

  Pixels(this.width, this.height, this.bytes, {this.hasCode}) {
    if (width <= 0 || height <= 0 || bytes.length < 4 * width * height) {
      throw const FormatException('Not a picture');
    }
  }

  /// The part from [left], [top], [across] wide and [down] high, brought to [toWidth] × [toHeight]. Every pixel of it
  /// counts when it shrinks.
  Pixels scaled(int toWidth, int toHeight, {double left = 0, double top = 0, double? across, double? down}) {
    final columns = _weights(left, across ?? width.toDouble(), width, toWidth);
    final rows = _weights(top, down ?? height.toDouble(), height, toHeight);
    final firstRow = rows.first.$1;
    final lastRow = rows.map((row) => row.$1 + row.$2.length).reduce(max);
    final between = Float32List(3 * toWidth * (lastRow - firstRow));
    var out = 0;
    for (var y = firstRow; y < lastRow; y++) {
      for (final (first, weights) in columns) {
        var r = 0.0;
        var g = 0.0;
        var b = 0.0;
        var at = 4 * (y * width + first);
        for (var i = 0; i < weights.length; i++) {
          final weight = weights[i];
          r += bytes[at] * weight;
          g += bytes[at + 1] * weight;
          b += bytes[at + 2] * weight;
          at += 4;
        }
        between[out++] = r;
        between[out++] = g;
        between[out++] = b;
      }
    }
    final result = Uint8List(4 * toWidth * toHeight);
    out = 0;
    for (final (first, weights) in rows) {
      for (var x = 0; x < toWidth; x++) {
        var r = 0.0;
        var g = 0.0;
        var b = 0.0;
        var at = 3 * ((first - firstRow) * toWidth + x);
        for (var i = 0; i < weights.length; i++) {
          final weight = weights[i];
          r += between[at] * weight;
          g += between[at + 1] * weight;
          b += between[at + 2] * weight;
          at += 3 * toWidth;
        }
        result[out++] = _byte(r);
        result[out++] = _byte(g);
        result[out++] = _byte(b);
        result[out++] = 255;
      }
    }
    return Pixels(toWidth, toHeight, result);
  }

  static int _byte(double value) => value <= 0
      ? 0
      : value >= 255
      ? 255
      : (value + 0.5).toInt();

  static List<(int, Float64List)> _weights(double from, double length, int size, int to) {
    final scale = length / to;
    final reach = max(1.0, scale);
    return [
      for (var i = 0; i < to; i++)
        if (from + (i + 0.5) * scale case final centre)
          if (max(0, (centre - reach + 0.5).floor()) case final first)
            if (min(size, (centre + reach + 0.5).floor()) case final last)
              () {
                final start = min(first, size - 1);
                final weights = Float64List(max(1, last - start));
                var sum = 0.0;
                for (var n = 0; n < weights.length; n++) {
                  sum += weights[n] = max(0, 1 - ((start + n + 0.5 - centre) / reach).abs());
                }
                if (sum == 0) {
                  weights[0] = sum = 1;
                }
                for (var n = 0; n < weights.length; n++) {
                  weights[n] /= sum;
                }
                return (start, weights);
              }(),
    ];
  }

  /// The largest square of the middle, [side] wide
  Pixels middle(int side) {
    final short = min(width, height).toDouble();
    return scaled(side, side, left: (width - short) / 2, top: (height - short) / 2, across: short, down: short);
  }

  /// Not larger than [edge], sides in whole steps of [step]
  Pixels within(int edge, {int step = 1}) {
    final scale = min(1.0, edge / max(width, height));
    int side(int length) => max(step, (length * scale / step).round() * step);
    final (w, h) = (side(width), side(height));
    return w == width && h == height ? this : scaled(w, h);
  }

  /// [toWidth] × [toHeight] pixels; [from] tells which place of this picture each of them shows.
  Pixels sampled(int toWidth, int toHeight, Point2 Function(double x, double y) from) {
    final result = Uint8List(4 * toWidth * toHeight);
    var out = 0;
    for (var y = 0; y < toHeight; y++) {
      for (var x = 0; x < toWidth; x++) {
        final place = from(x + 0.5, y + 0.5);
        final px = place.x - 0.5;
        final py = place.y - 0.5;
        if (px > -1 && py > -1 && px < width && py < height) {
          final x0 = px.floor();
          final y0 = py.floor();
          final fx = px - x0;
          final fy = py - y0;
          final left = max(0, x0);
          final right = min(width - 1, x0 + 1);
          final above = max(0, y0);
          final below = min(height - 1, y0 + 1);
          final a = 4 * (above * width + left);
          final b = 4 * (above * width + right);
          final c = 4 * (below * width + left);
          final d = 4 * (below * width + right);
          for (var n = 0; n < 3; n++) {
            result[out + n] = _byte(
              (bytes[a + n] * (1 - fx) + bytes[b + n] * fx) * (1 - fy) +
                  (bytes[c + n] * (1 - fx) + bytes[d + n] * fx) * fy,
            );
          }
        }
        result[out + 3] = 255;
        out += 4;
      }
    }
    return Pixels(toWidth, toHeight, result);
  }

  /// All reds, then all greens, then all blues, as models want them: (value − [mean]) / [spread]. [isBlueFirst] turns
  /// the order around.
  void planes(
    Float32List into, {
    int at = 0,
    List<double> mean = const [0, 0, 0],
    List<double> spread = const [1, 1, 1],
    bool isBlueFirst = false,
  }) {
    final count = width * height;
    for (var plane = 0; plane < 3; plane++) {
      final color = isBlueFirst ? 2 - plane : plane;
      final (m, s) = (mean[plane], 1 / spread[plane]);
      var from = color;
      var to = at + plane * count;
      for (var i = 0; i < count; i++) {
        into[to++] = (bytes[from] - m) * s;
        from += 4;
      }
    }
  }
}
