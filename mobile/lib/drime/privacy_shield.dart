import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:logging/logging.dart';

/// Keeps hidden photos out of the picture that Android takes of the app for the list of recent apps. That covers whatever
/// lies above the locked folder as well: the viewer, a slideshow and sheets.
class PrivacyShield with WidgetsBindingObserver {
  static final _log = Logger('PrivacyShield');

  /// How long the last hidden photo can still be seen while its page goes
  static const _leaving = Duration(milliseconds: 500);

  final PermissionApi _phone;
  var _isOn = false;
  Timer? _ending;

  PrivacyShield(this._phone) {
    WidgetsBinding.instance.addObserver(this);
  }

  /// Before the first hidden photo is drawn
  Future<void> raise() async {
    _isOn = true;
    _ending?.cancel();
    _ending = null;
    await _set(true);
  }

  /// The locked folder is locked again. Not before the app is in front: Android takes its picture just when the app
  /// leaves, which is also when the folder locks.
  void lower() {
    _isOn = false;
    if (WidgetsBinding.instance.lifecycleState case null || AppLifecycleState.resumed) {
      _end();
    }
  }

  void _end() {
    _ending?.cancel();
    _ending = Timer(_leaving, () {
      _ending = null;
      unawaited(_set(false));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!_isOn && _isSet) {
        _end();
      }
    } else {
      _ending?.cancel();
      _ending = null;
    }
  }

  var _isSet = false;

  Future<void> _set(bool isPrivate) async {
    try {
      await _phone.setPrivate(isPrivate);
      _isSet = isPrivate;
    } catch (error, stack) {
      _log.warning('The picture in the list of recent apps could not be changed', error, stack);
    }
  }
}
