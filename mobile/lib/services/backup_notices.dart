import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/services/backup_gate.dart';
import 'package:logging/logging.dart';

enum BackupNoticeKind { finished, stopped, waiting }

final backupNoticesProvider = Provider((_) => const BackupNotices());

/// Tells what became of the backup while the app was closed, if the person wants that (`Notices` of the iPhone app):
/// it is finished, it stopped because Drime is full, or photos have been waiting for two days.
class BackupNotices {
  /// Fewer photos are not worth a word.
  static const enough = 10;
  static const payload = 'backup';

  final Future<void> Function(BackupNoticeKind kind, String title, String body) _show;
  final DateTime Function() _now;

  const BackupNotices({this._show = _post, this._now = DateTime.now});

  static Map<String, Object?> get _known {
    try {
      return jsonDecode(Store.tryGet(StoreKey.backupNotices) ?? '{}') as Map<String, Object?>;
    } catch (_) {
      return const {};
    }
  }

  static Future<void> _keep(Map<String, Object?> known) => Store.put(StoreKey.backupNotices, jsonEncode(known));

  static bool _isOlder(Object? time, DateTime now, Duration age) =>
      now.millisecondsSinceEpoch - ((time as num?) ?? 0) > age.inMilliseconds;

  /// After a run while the app was not in front. [sent]: photos that got to Drime in it. [left]: what still waits.
  /// [full]: what Drime said when it had no space for more. Never fails.
  Future<void> afterRun({required int sent, required int left, required bool isFinished, String? full}) async {
    try {
      final known = {..._known};
      known['sent'] = ((known['sent'] as num?) ?? 0) + sent;
      if (SettingsRepository.instance.appConfig.backup.notify) {
        await _tell(known, left: left, isFinished: isFinished, full: full);
      }
      await _keep(known);
    } catch (error, stack) {
      Logger('BackupNotices').warning('Could not tell about the backup', error, stack);
    }
  }

  Future<void> _tell(Map<String, Object?> known, {required int left, required bool isFinished, String? full}) async {
    final t = StaticTranslations.instance;
    final now = _now();
    final total = ((known['sent'] as num?) ?? 0).toInt();
    if (full != null) {
      if (_isOlder(known['full'], now, const Duration(days: 1))) {
        known['full'] = now.millisecondsSinceEpoch;
        await _show(.stopped, t.backup_stopped, full);
      }
      return;
    }
    if (isFinished && left == 0) {
      if (total >= enough) {
        known['sent'] = 0;
        await _show(.finished, t.backup_finished, t.backup_finished_description(count: total));
      }
      return;
    }
    // (once until the app was open again; without a time nobody has left it yet)
    if (left >= enough &&
        !BackupGate.isPaused &&
        known['toldWaiting'] != true &&
        known['open'] != null &&
        _isOlder(known['open'], now, const Duration(days: 2))) {
      known['toldWaiting'] = true;
      await _show(.waiting, t.backup_waiting_long(count: left), t.backup_waiting_long_description);
    }
  }

  /// The app is open: nothing of it is news any more.
  Future<void> opened() async {
    try {
      await _keep({'full': _known['full'], 'open': _now().millisecondsSinceEpoch});
      await clear();
    } catch (error, stack) {
      Logger('BackupNotices').warning('Could not take back what was told', error, stack);
    }
  }

  static Future<void> clear() async {
    for (final kind in BackupNoticeKind.values) {
      await FlutterLocalNotificationsPlugin().cancel(id: _id(kind)).catchError((_) {});
    }
  }

  static int _id(BackupNoticeKind kind) => 7140 + kind.index;

  static Future<void> _post(BackupNoticeKind kind, String title, String body) async {
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(settings: ReconnectNotice.settings);
    await plugin.show(
      id: _id(kind),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'backup_results',
          StaticTranslations.instance.backup_notify_channel,
          styleInformation: BigTextStyleInformation(body),
        ),
      ),
      payload: payload,
    );
  }
}
