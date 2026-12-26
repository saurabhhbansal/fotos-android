import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/video_picture_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/images/VideoPictureApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.images', includeErrorClass: false),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
@HostApi()
abstract class VideoPictureApi {
  /// A JPEG of the video's beginning, at most [size] pixels wide and high. null if this phone can't read the video.
  @async
  Uint8List? picture(String url, Map<String, String> headers, int size);
}
