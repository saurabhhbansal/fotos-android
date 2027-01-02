import 'dart:async';

import 'package:immich_mobile/domain/services/app_hold.service.dart';
import 'package:immich_mobile/drime/restore_originals.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/utils/bytes_units.dart';

/// How a restore that is under way stands, in one line
String restoreStatus(Translations t, RestoreOriginals restore) => switch (restore.waitsFor) {
  _ when restore.state.isPaused => t.restore_paused,
  RestoreWait.charger => t.restore_waits_charger,
  RestoreWait.wifi => t.restore_waits_wifi,
  RestoreWait.connection => t.restore_unreachable,
  RestoreWait.permission => t.restore_waits_permission,
  null when restore.isRunning => t.restore_left(count: restore.left, space: formatBytes(restore.leftBytes)),
  null => t.restore_waits,
};

/// Keeps the app going while a restore does, also with the screen off, and says in the notification how far it is. Its
/// button pauses the restore.
class RestoreNotice {
  final AppHold _hold;
  final DateTime Function() _now;
  bool _isHeld = false;
  String? _told;
  DateTime? _toldAt;

  RestoreNotice(this._hold, {this._now = DateTime.now});

  /// To be called whenever [restore] changes
  void follow(RestoreOriginals restore) {
    if (!restore.goesOn) {
      end();
      return;
    }
    if (!_isHeld) {
      _isHeld = true;
      _told = null;
      _toldAt = null;
      final t = StaticTranslations.instance;
      unawaited(
        _hold.begin(
          HoldUser.restore,
          title: t.restore_notification_title,
          stopLabel: t.pause,
          onStop: () => unawaited(restore.pause()),
        ),
      );
    }
    final text = restoreStatus(StaticTranslations.instance, restore);
    final now = _now();
    // thousands of photos would otherwise change it many times a second
    if (text == _told || (_toldAt != null && now.difference(_toldAt!) < const Duration(seconds: 1))) {
      return;
    }
    _told = text;
    _toldAt = now;
    // (in MiB, which fits what Android takes for a progress bar)
    final done = restore.state.doneBytes >> 20;
    unawaited(_hold.progress(HoldUser.restore, text, done: done, total: done + (restore.leftBytes >> 20)));
  }

  void end() {
    if (_isHeld) {
      _isHeld = false;
      unawaited(_hold.end(HoldUser.restore));
    }
  }
}
