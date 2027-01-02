import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/background_visit.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/backup/background_history.provider.dart';
import 'package:intl/intl.dart';

/// What really happened lately while the app was closed, as "Recent Activity" of the iPhone app. Many phones keep apps
/// from working then; here that can be seen.
@RoutePage()
class BackgroundActivityPage extends ConsumerWidget {
  /// As many as the iPhone app shows
  static const shown = 10;

  const BackgroundActivityPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visits = ref.watch(backgroundHistoryProvider).value;
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(title: Text(context.t.backup_activity)),
      body: visits == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () async => ref.invalidate(backgroundHistoryProvider),
              child: ListView(
                children: [
                  if (visits.isEmpty) ListTile(title: Text(context.t.backup_activity_empty)),
                  for (final visit in visits.take(shown))
                    ListTile(
                      leading: Icon(_icon(visit, now), color: context.colorScheme.onSurfaceVariant),
                      title: Text(_title(context.t, visit.kind)),
                      subtitle: Text(_result(context.t, visit, now)),
                      trailing: Text(DateFormat.MMMd().add_jm().format(visit.at)),
                    ),
                ],
              ),
            ),
    );
  }

  static IconData _icon(BackgroundVisit visit, DateTime now) => switch (null) {
    _ when visit.isRunning(now) => Icons.sync,
    _ when visit.wasCutShort(now) => Icons.warning_amber_rounded,
    _ => Icons.check_circle_outline,
  };

  static String _title(Translations t, BackgroundVisitKind kind) => switch (kind) {
    .check => t.backup_activity_check,
    .look => t.backup_activity_look,
    .continued => t.backup_activity_continued,
  };

  static String _result(Translations t, BackgroundVisit visit, DateTime now) {
    if (visit.isRunning(now)) {
      return t.backup_activity_running;
    }
    return [
      visit.saved > 0 ? t.backup_activity_saved(count: visit.saved) : t.backup_activity_nothing,
      if (visit.length case final length? when length.inSeconds > 0)
        length.inMinutes > 0
            ? t.backup_activity_minutes(minutes: length.inMinutes)
            : t.backup_activity_seconds(seconds: length.inSeconds),
      if (visit.wasCutShort(now)) t.backup_activity_stopped,
    ].join(' · ');
  }
}
