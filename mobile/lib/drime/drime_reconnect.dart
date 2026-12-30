import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:logging/logging.dart';

/// Whether Drime has ended the sign-in of this phone. Everything stays as it is then, but only signing in again lets the
/// backup go on. Until then there is no work in the background: it could only fail, each time anew.
class ReconnectNotifier extends Notifier<bool> {
  static final _log = Logger('Reconnect');

  /// What the phone was told last about working in the background
  bool? _isWorking;

  @override
  bool build() => false;

  Future<void> refresh() async {
    var needs = false;
    try {
      needs = (await DrimeService.instance.call('state'))['needsReconnect'] == true;
    } catch (error, stack) {
      _log.warning('Could not read the state of the sign-in', error, stack);
      if (_isWorking != null) {
        return;
      }
    }
    state = needs;
    if (_isWorking == !needs) {
      return;
    }
    _isWorking = !needs;
    final worker = ref.read(backgroundWorkerFgServiceProvider);
    if (needs) {
      await worker.disable();
    } else {
      await worker.enable();
      await ReconnectNotice.clear();
    }
  }
}

final reconnectProvider = NotifierProvider<ReconnectNotifier, bool>(ReconnectNotifier.new);

/// The notification that the backup waits for a new sign-in. It comes once for each ended sign-in, only from the
/// background, and only if notifications are allowed anyway.
abstract final class ReconnectNotice {
  static const _id = 7139;
  static const payload = 'reconnect';

  static const settings = InitializationSettings(
    android: AndroidInitializationSettings('@drawable/notification_icon'),
    iOS: DarwinInitializationSettings(),
  );

  /// For the work in the background. Returns whether the sign-in has ended, so that there is nothing to do any more.
  static Future<bool> tell() async {
    final drime = DrimeService.instance;
    if ((await drime.call('state'))['needsReconnect'] != true) {
      return false;
    }
    final plugin = FlutterLocalNotificationsPlugin();
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (await android?.areNotificationsEnabled() != true || (await drime.call('state/tell'))['tell'] != true) {
      return true;
    }
    final t = StaticTranslations.instance;
    await plugin.initialize(settings: settings);
    await plugin.show(
      id: _id,
      title: t.reconnect_drime,
      body: t.reconnect_drime_notice,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'drime_sign_in',
          t.reconnect_drime_channel,
          styleInformation: BigTextStyleInformation(t.reconnect_drime_notice),
        ),
      ),
      payload: payload,
    );
    return true;
  }

  static Future<void> clear() => FlutterLocalNotificationsPlugin().cancel(id: _id).catchError((_) {});

  /// Whether the app was opened with this notification
  static Future<bool> hasOpenedApp() async {
    try {
      final details = await FlutterLocalNotificationsPlugin().getNotificationAppLaunchDetails();
      return details?.didNotificationLaunchApp == true &&
          details?.notificationResponse?.payload == payload &&
          (await DrimeService.instance.call('state'))['needsReconnect'] == true;
    } catch (_) {
      return false;
    }
  }
}

/// Says that Drime wants a new sign-in, with the way there. Takes no space otherwise.
class ReconnectCard extends ConsumerWidget {
  const ReconnectCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(reconnectProvider)) {
      return const SizedBox.shrink();
    }
    return Card.filled(
      color: context.colorScheme.errorContainer,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Text(
              context.t.reconnect_drime,
              style: context.textTheme.titleSmall?.copyWith(color: context.colorScheme.onErrorContainer),
            ),
            const SizedBox(height: 4),
            Text(
              context.t.reconnect_drime_description,
              style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onErrorContainer),
            ),
            Align(
              alignment: .centerRight,
              child: FilledButton(
                onPressed: () => unawaited(context.pushRoute(const ReconnectRoute())),
                child: Text(context.t.reconnect_drime_button),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
