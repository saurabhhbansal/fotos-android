import 'dart:math';
import 'dart:ui';

/// A finger on the time bar of a video, by the rules of the iPhone app (`PlaybackInput`): touching it does not move the
/// video, dragging carries it on from where it is, ever more finely the further the finger is from the bar, and only a
/// tap jumps to the place that was tapped.
class ScrubInput {
  /// How far the finger may wobble and still have tapped
  static const _slop = Offset(4, 12);

  final Offset _start;
  final double _width;
  double _previousX;

  /// Where in the video, from 0 to 1
  double fraction;

  /// The place of the bar under the first touch
  final double tapped;

  /// How much of the finger's way counts
  double speed = 1;

  /// A drag, not a tap
  bool hasMoved = false;

  /// [touch] is measured from the left end of a bar [width] long, [from] is where the video is
  ScrubInput({required Offset touch, required double width, required double from})
    : _start = touch,
      _width = max(width, 1),
      _previousX = touch.dx,
      fraction = from.clamp(0, 1),
      tapped = (touch.dx / max(width, 1)).clamp(0, 1);

  void move(Offset to) {
    final away = to - _start;
    if (away.dx.abs() > _slop.dx || away.dy.abs() > _slop.dy) {
      hasMoved = true;
    }
    speed = switch (away.dy.abs()) {
      < 44 => 1,
      < 88 => 0.5,
      < 132 => 0.25,
      _ => 0.1,
    };
    fraction = (fraction + (to.dx - _previousX) / _width * speed).clamp(0, 1);
    _previousX = to.dx;
  }
}
