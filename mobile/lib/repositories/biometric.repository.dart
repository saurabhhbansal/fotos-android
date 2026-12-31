import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:local_auth/local_auth.dart';

final biometricRepositoryProvider = Provider((ref) => BiometricRepository(LocalAuthentication()));

class BiometricRepository {
  final LocalAuthentication _localAuth;

  const BiometricRepository(this._localAuth);

  Future<bool> hasLock() => _localAuth.isDeviceSupported();

  /// With fingerprint or face, or else with the phone's PIN, pattern or password
  Future<bool> authenticate(String? message) =>
      _localAuth.authenticate(localizedReason: message ?? StaticTranslations.instance.please_auth_to_access);
}
