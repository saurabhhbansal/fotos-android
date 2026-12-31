import 'package:immich_mobile/data/db/util/datetime_clamp_type.dart';
import 'package:intl/intl.dart';

DateTime? tryFromSecondsSinceEpoch(int? secondsSinceEpoch, {bool isUtc = false}) {
  if (secondsSinceEpoch == null) {
    return null;
  }

  final milliSeconds = secondsSinceEpoch * 1000;
  try {
    return DateTime.fromMillisecondsSinceEpoch(milliSeconds, isUtc: isUtc);
  } catch (e) {
    return null;
  }
}

final _groupDateFormat = DateFormat('yyyy-MM-dd', 'en_US');

// the columns store clamped dates, the group date has to name the same day
String timelineGroupDate(DateTime value) => _groupDateFormat.format(clampDateTime(value));

/// As Drime gets it: the time on the clock, and how far that is from UTC (`2026-12-31T18:00:00.000+05:30`)
String isoWithOffset(DateTime time) {
  final local = time.toLocal();
  final offset = local.timeZoneOffset;
  String two(int number) => number.toString().padLeft(2, '0');
  final minutes = offset.inMinutes.abs();
  return '${local.toIso8601String()}${offset.isNegative ? '-' : '+'}${two(minutes ~/ 60)}:${two(minutes % 60)}';
}
