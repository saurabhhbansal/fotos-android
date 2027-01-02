import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/people_consent.dart';

/// Into the library after signing in, with the question about the backup where it has not been answered
void enterLibrary(StackRouter router) {
  // asked once
  final needsConsent = !SettingsRepository.instance.appConfig.backup.decided;
  final navigator = router.navigatorKey.currentState;
  unawaited(router.replaceAll([const TabShellRoute(), if (needsConsent) const BackupConsentRoute()]));
  if (!needsConsent && navigator != null) {
    unawaited(askAboutPeopleOnce(navigator));
  }
}
