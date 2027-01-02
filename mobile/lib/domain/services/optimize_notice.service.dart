import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:logging/logging.dart';

/// The notification that says photos are ready to be removed; a tap on it opens the review.
class OptimizeNotice {
  static final _log = Logger('OptimizeNotice');
  static const payload = 'optimize';
  static const _id = 7150;

  const OptimizeNotice();

  Future<void> show(({int count, int bytes}) ready) async {
    try {
      final t = StaticTranslations.instance;
      final title = t.optimize_ready_title(space: formatBytes(ready.bytes));
      final body = t.optimize_ready_body(count: ready.count);
      final plugin = FlutterLocalNotificationsPlugin();
      await plugin.initialize(settings: ReconnectNotice.settings);
      await plugin.show(
        id: _id,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'free_up_space',
            t.optimize_title,
            styleInformation: BigTextStyleInformation(body),
          ),
        ),
        payload: payload,
      );
    } catch (error, stack) {
      _log.warning('Could not say that photos are ready', error, stack);
    }
  }

  Future<void> clear() => FlutterLocalNotificationsPlugin().cancel(id: _id).catchError((_) {});

  /// Whether the app was opened with this notification
  static Future<bool> hasOpenedApp() async {
    try {
      final details = await FlutterLocalNotificationsPlugin().getNotificationAppLaunchDetails();
      return details?.didNotificationLaunchApp == true && details?.notificationResponse?.payload == payload;
    } catch (_) {
      return false;
    }
  }
}
