import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';

/// Does this phone have a trash for photos, from which they can be brought back? Android has one since version 11.
final phoneTrashProvider = FutureProvider<bool>(
  (ref) async =>
      !CurrentPlatform.isAndroid || await ref.watch(permissionRepositoryProvider).getAndroidSdkVersion() >= 30,
);
