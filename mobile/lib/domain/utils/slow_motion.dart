import 'dart:math';

/// A video with many pictures a second is slow motion: a short piece at the start and at the end plays as it was, the
/// middle slowly. The same numbers as in the iPhone app (SlowMo.swift). All times in seconds.
class SlowMotion {
  final double from;
  final double to;

  /// How many times slower
  final double factor;

  const SlowMotion({required this.from, required this.to, required this.factor});

  /// null: the video plays normally. One that the camera saved slowed down has an ordinary number of pictures a second.
  static SlowMotion? of({required double? framesPerSecond, required double duration}) {
    if (framesPerSecond == null || framesPerSecond < 100 || duration <= 0.5) {
      return null;
    }
    final lead = min(0.6, duration * 0.12);
    return SlowMotion(
      from: lead,
      to: max(lead, duration - lead),
      factor: (framesPerSecond / 30).roundToDouble().clamp(2, 8),
    );
  }

  double speedAt(double source) => source >= from && source < to ? 1 / factor : 1;

  /// When the moment [source] of the file is seen
  double play(double source) {
    if (source <= from) {
      return source;
    }
    return source <= to ? from + (source - from) * factor : from + (to - from) * factor + source - to;
  }

  /// The moment of the file that is seen after [played] seconds
  double source(double played) {
    if (played <= from) {
      return played;
    }
    final end = from + (to - from) * factor;
    return played <= end ? from + (played - from) / factor : to + played - end;
  }
}
