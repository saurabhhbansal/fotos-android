import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/privacy_shield.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';

/// (it lives as long as the app)
final privacyShieldProvider = Provider((ref) => PrivacyShield(ref.watch(permissionApiProvider)));
