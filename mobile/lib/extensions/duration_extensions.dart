extension TZOffsetExtension on Duration {
  /// Formats the duration in the format of ±HH:MM
  String formatAsOffset() =>
      "${isNegative ? '-' : '+'}${inHours.abs().toString().padLeft(2, '0')}:${inMinutes.abs().remainder(60).toString().padLeft(2, '0')}";
}

extension DurationFormatExtension on Duration {
  String format() {
    final seconds = inSeconds.remainder(60).toString().padLeft(2, '0');
    final minutes = inMinutes.remainder(60).toString().padLeft(2, '0');
    if (inHours == 0) {
      return "$minutes:$seconds";
    }
    final hours = inHours.toString().padLeft(2, '0');
    return "$hours:$minutes:$seconds";
  }

  /// [format] with hundredths of a second
  String formatExact() => '${format()}.${(inMilliseconds.remainder(1000) ~/ 10).toString().padLeft(2, '0')}';
}
