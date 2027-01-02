import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';

/// A key on the clipboard: marked as a secret, and gone after a while, as on the iPhone
class SecretClipboard {
  static const lifetime = Duration(minutes: 10);
  static final instance = SecretClipboard();

  final Future<void> Function(String) _put;
  final DateTime Function() _now;

  /// What is to be taken off the clipboard again, and from when on
  String? _secret;
  DateTime? _until;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;

  SecretClipboard({Future<void> Function(String)? put, this._now = DateTime.now}) : _put = put ?? SmartApi().copySecret;

  Future<void> copy(String secret) async {
    await _put(secret);
    _secret = secret;
    _until = _now().add(lifetime);
    _timer?.cancel();
    _timer = Timer(lifetime, () => unawaited(clear()));
    // the timer stands still while the phone sleeps, and Android lets only the app in front read the clipboard
    _lifecycle ??= AppLifecycleListener(onResume: () => unawaited(clear()));
  }

  /// Once the time is over. Only the secret is removed, never what was copied since.
  @visibleForTesting
  Future<void> clear() async {
    final secret = _secret;
    final until = _until;
    if (secret == null || until == null || _now().isBefore(until)) {
      return;
    }
    final held = await Clipboard.getData(Clipboard.kTextPlain);
    // null: it can't be read now. The next time the app comes to the front.
    if (held == null || _secret != secret) {
      return;
    }
    _secret = null;
    if (held.text == secret) {
      await Clipboard.setData(const ClipboardData(text: ''));
    }
  }
}
