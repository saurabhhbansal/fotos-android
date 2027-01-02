import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/domain/models/background_visit.dart';
import 'package:logging/logging.dart';

/// The last times the app worked in the background (`BackgroundHistory` of the iPhone app), newest first. It is a record
/// only: nothing here ever fails, so that the work itself is never held up.
class BackgroundHistoryRepository {
  static const kept = 40;

  final Future<Directory> Function() _directory;

  const BackgroundHistoryRepository(this._directory);

  Future<File> get _file async => File('${(await _directory()).path}/background-history.json');

  Future<List<BackgroundVisit>> read() async {
    try {
      final file = await _file;
      if (!file.existsSync()) {
        return const [];
      }
      final json = jsonDecode(await file.readAsString()) as List<dynamic>;
      return [for (final entry in json) ?BackgroundVisit.fromJson(entry as Map<String, dynamic>)];
    } catch (error, stack) {
      _log.warning('The record of the work in the background could not be read', error, stack);
      return const [];
    }
  }

  /// Notes [visit], in place of the one of its kind that began at the same time
  Future<void> note(BackgroundVisit visit) async {
    try {
      final visits = [
        visit,
        for (final other in await read())
          // (the file keeps milliseconds only)
          if (other.kind != visit.kind || other.at.millisecondsSinceEpoch != visit.at.millisecondsSinceEpoch) other,
      ]..sort((a, b) => b.at.compareTo(a.at));
      final file = await _file;
      final next = File('${file.path}.new');
      await next.writeAsString(jsonEncode([for (final visit in visits.take(kept)) visit.toJson()]), flush: true);
      await next.rename(file.path);
    } catch (error, stack) {
      _log.warning('The work in the background could not be noted', error, stack);
    }
  }

  static final _log = Logger('BackgroundHistory');
}
