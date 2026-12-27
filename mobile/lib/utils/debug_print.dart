import 'package:flutter/foundation.dart';

/// The try on an emulator has no other way to see what went wrong
const _isTried = bool.fromEnvironment('FOTOS_TRIED');

@pragma('vm:prefer-inline')
void dPrint(String Function() message) {
  if (kDebugMode || _isTried) {
    debugPrint(message());
  }
}
