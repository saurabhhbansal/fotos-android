import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/repositories/biometric.repository.dart';

final localAuthServiceProvider = Provider((ref) => LocalAuthService(ref.watch(biometricRepositoryProvider)));

class LocalAuthService {
  final BiometricRepository _biometricRepository;

  const LocalAuthService(this._biometricRepository);

  /// Whether this phone has a lock: a PIN, pattern or password, with or without fingerprint and face
  Future<bool> hasLock() => _biometricRepository.hasLock();

  Future<bool> authenticate([String? message]) => _biometricRepository.authenticate(message);
}
