import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:immich_mobile/services/local_auth.service.dart';
import 'package:immich_mobile/services/toast.service.dart';
import 'package:logging/logging.dart';

/// Hidden and deleted photos open with the phone's own lock: fingerprint, face, or its PIN, pattern or password. There is
/// nothing to set up. A phone without a lock opens them right away, unless there is still a PIN of an earlier version.
class LockedGuard extends AutoRouteGuard {
  final ApiService _apiService;
  final LocalAuthService _localAuth;
  final ToastService _toasts;
  final _log = Logger("LockedGuard");

  LockedGuard(this._apiService, this._localAuth, this._toasts);

  @override
  Future<void> onNavigation(NavigationResolver resolver, StackRouter router) async {
    var isOpen = false;
    try {
      isOpen = await _open(router);
    } catch (error, stack) {
      _log.severe('The lock could not be opened', error, stack);
      _toasts.error(StaticTranslations.instance.failed_to_authenticate);
    }
    resolver.next(isOpen);
  }

  Future<bool> _open(StackRouter router) async {
    // only with a sign-in that Drime still accepts
    if (DrimeService.isRunning && (await DrimeService.instance.call('state'))['needsReconnect'] == true) {
      unawaited(router.push(const ReconnectRoute()));
      return false;
    }

    final status = await _apiService.authenticationApi.getAuthStatus();
    if (status == null) {
      return false;
    }
    if (status.isElevated) {
      return true;
    }
    if (await _localAuth.hasLock()) {
      try {
        if (!await _localAuth.authenticate()) {
          return false;
        }
      } on PlatformException catch (error) {
        // too many tries, for example. The next one asks again.
        _log.warning('The lock of the phone did not open: ${error.code}');
        _toasts.error(StaticTranslations.instance.failed_to_authenticate);
        return false;
      }
    } else if (status.pinCode) {
      // it opens the folder itself
      return await router.push<bool>(const PinAuthRoute()) ?? false;
    }
    await DrimeService.instance.call('unlock');
    return true;
  }
}
