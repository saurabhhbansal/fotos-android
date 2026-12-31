import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/device_permission.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';

final galleryPermissionServiceProvider = Provider((ref) {
  return DevicePermissionService(ref.watch(permissionRepositoryProvider));
});

class GalleryPermissionNotifier extends StateNotifier<DevicePermissionStatus> {
  /// Until Android has answered, nothing is said to be missing
  GalleryPermissionNotifier(this._service) : super(.granted) {
    unawaited(getGalleryPermissionStatus());
  }

  final DevicePermissionService _service;

  // ignore: unused-code
  bool get hasPermission => state.hasAccess;

  Future<DevicePermissionStatus> requestGalleryPermission() async => state = await _service.requestGallery();

  bool _hasAsked = false;

  /// Asks once more at the start when access is missing: Android takes it away from apps that are not used for a while. It
  /// shows nothing to somebody who said no for good, and the app does not ask who wants to be left alone.
  Future<void> askAgain() async {
    if (!_hasAsked &&
        !(Store.tryGet(StoreKey.photosNotNow) ?? false) &&
        !(await getGalleryPermissionStatus()).hasAccess) {
      await requestGalleryPermission();
    }
    _hasAsked = true;
  }

  Future<DevicePermissionStatus> getGalleryPermissionStatus() async => state = await _service.galleryStatus();
}

final galleryPermissionNotifier = StateNotifierProvider<GalleryPermissionNotifier, DevicePermissionStatus>(
  (ref) => GalleryPermissionNotifier(ref.watch(galleryPermissionServiceProvider)),
);
