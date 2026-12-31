import 'dart:async';

import 'package:logging/logging.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the screen on for as long as anything needs it.
abstract final class KeepAwake {
  static final _needs = <Object>{};

  static void set(Object need, {required bool isOn}) {
    if (isOn ? !_needs.add(need) : !_needs.remove(need)) {
      return;
    }
    unawaited(
      WakelockPlus.toggle(enable: _needs.isNotEmpty).catchError((Object error, StackTrace stack) {
        Logger('KeepAwake').warning('Could not change whether the screen stays on', error, stack);
      }),
    );
  }
}
