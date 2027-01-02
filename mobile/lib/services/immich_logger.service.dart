import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/logger/database.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/log.model.dart';
import 'package:immich_mobile/domain/services/log.service.dart';
import 'package:immich_mobile/infrastructure/repositories/log.repository.dart';
import 'package:immich_mobile/services/problem_report.dart';
import 'package:immich_mobile/utils/log_text.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// The log as a file somebody can send: how the app stands, then every line that is kept.
abstract final class ImmichLogger {
  // the startup error screen can show before the log service starts, and then the startup error was not logged
  static Future<List<LogMessage>> _read(String? startupError) async {
    try {
      return await LogService.I.getMessages(limit: null);
    } on LoggerUnInitializedException {
      final logs = DriftLogger.sqlite(await openSqliteConnection(name: 'immich_logs'));
      try {
        return [
          // if the log service had started, main would have logged this already
          if (startupError != null)
            LogMessage(message: startupError, level: LogLevel.severe, createdAt: DateTime.now()),
          ...await LogRepository(logs).getAll(limit: null),
        ];
      } finally {
        await logs.close();
      }
    }
  }

  /// One entry, cleaned once more: some were stored before lines were cleaned as they are now.
  static String format(LogMessage entry) {
    final level = entry.level.name.padRight(8);
    final logger = (entry.logger ?? '-').padRight(20);
    final error = entry.error == null ? '' : ' ${LogText.error(entry.error!)} |';
    final stack = entry.stack == null ? '' : '\n${LogText.stack(entry.stack!)}';
    return '${entry.createdAt} | $level | $logger | ${LogText.message(entry.message)} |$error$stack';
  }

  /// The app's providers around [context]; null on the start-up error page, which has none
  static ProviderContainer? appOf(BuildContext context) {
    try {
      return ProviderScope.containerOf(context, listen: false);
    } on StateError {
      return null;
    }
  }

  /// The report somebody sends: how the app stands ([ProblemReport]), then the log, oldest line first. With
  /// [maxLength] the head stays whole and the oldest lines of the log are left out.
  static Future<String> report(ProviderContainer? app, {String? startupError, int? maxLength}) async {
    final head = '${await ProblemReport.head(app)}\n== Log\n';
    return head + newest((await _read(startupError)).map(format), maxLength == null ? null : maxLength - head.length);
  }

  /// [lines] come newest first, as the log is kept; the text has them oldest first, as many as fit in [maxLength].
  static String newest(Iterable<String> lines, int? maxLength) {
    final kept = <String>[];
    var length = 0;
    for (final line in lines) {
      length += line.length + 1;
      if (maxLength != null && length > maxLength) {
        break;
      }
      kept.add(line);
    }
    return [for (final line in kept.reversed) '$line\n'].join();
  }

  static Future<void> shareLogs(BuildContext context, {String? startupError}) async {
    final text = await report(appOf(context), startupError: startupError);
    if (context.mounted) {
      await share(context, text);
    }
  }

  /// Hands [text] on as a file, through Android's share sheet
  static Future<void> share(BuildContext context, String text) async {
    final tempDir = await getTemporaryDirectory();
    final dateTime = DateTime.now().toIso8601String().replaceAll(':', '-');
    final logFile = await File('${tempDir.path}/Fotos_log_$dateTime.txt').writeAsString(text, flush: true);

    if (!context.mounted) {
      return;
    }

    final box = context.findRenderObject() as RenderBox?;

    // Share file
    await Share.shareXFiles(
      [XFile(logFile.path)],
      subject: "Fotos logs $dateTime",
      sharePositionOrigin: box!.localToGlobal(Offset.zero) & box.size,
    ).then((value) => logFile.delete());
  }
}
