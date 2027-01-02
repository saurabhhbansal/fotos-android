import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';

typedef _Handler = Future<DevicePermissionStatus> Function(DevicePermission);

class DevicePermissionService {
  const DevicePermissionService(this._permissionRepository);

  /// READ/WRITE_EXTERNAL_STORAGE - Android 12.1
  static const _maxExternalStorageSdk = 32;

  final DevicePermissionRepository _permissionRepository;

  Future<DevicePermissionStatus> galleryStatus() => _gallery(_permissionRepository.getStatus);

  Future<DevicePermissionStatus> requestGallery() async {
    if (CurrentPlatform.isIOS || await _permissionRepository.getAndroidSdkVersion() <= _maxExternalStorageSdk) {
      return _gallery(_permissionRepository.request);
    }
    // together: one after the other, whoever allows only some photos has to choose them twice
    final statuses = await _permissionRepository.requestAll(const [.photos, .videos, .mediaLocation]);
    return _gallery((permission) async => statuses[permission] ?? .denied);
  }

  Future<DevicePermissionStatus> _gallery(_Handler handler) async {
    if (CurrentPlatform.isIOS) {
      return handler(.photos);
    }

    final sdkVersion = await _permissionRepository.getAndroidSdkVersion();
    final status = sdkVersion <= _maxExternalStorageSdk ? await handler(.storage) : await _photosAndVideos(handler);

    const minMediaLocationSdk = 29; // ACCESS_MEDIA_LOCATION - Android 10
    if (status.hasAccess && sdkVersion >= minMediaLocationSdk) {
      final mediaLocation = await handler(.mediaLocation);
      return mediaLocation.hasAccess ? status : mediaLocation;
    }

    return status;
  }

  Future<DevicePermissionStatus> _photosAndVideos(_Handler handler) async {
    final photos = await handler(.photos);
    if (!photos.hasAccess) {
      return photos;
    }

    final videos = await handler(.videos);
    if (!videos.hasAccess) {
      return videos;
    }

    return photos == .granted && videos == .granted ? .granted : .limited;
  }
}
