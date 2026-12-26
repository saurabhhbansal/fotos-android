import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/smart_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/smart/SmartApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.smart'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
/// Red, green, blue and alpha of every pixel, turned the way the picture is seen
class PixelData {
  const PixelData({required this.width, required this.height, required this.bytes});

  final int width;
  final int height;
  final Uint8List bytes;
}

/// Where a picture is: a photo or video of this phone, a picture file as bytes, or a video at an address
class PictureSource {
  const PictureSource({this.localId, this.isVideo = false, this.bytes, this.url, this.headers});

  final String? localId;
  final bool isVideo;
  final Uint8List? bytes;
  final String? url;
  final Map<String, String>? headers;
}

class PhoneState {
  const PhoneState({required this.isCharging, required this.isSaving, required this.isHot});

  final bool isCharging;

  /// Battery saver is on
  final bool isSaving;
  final bool isHot;
}

/// A file inside the app's package that is not compressed
class PackedFile {
  const PackedFile({required this.path, required this.offset, required this.length});

  final String path;
  final int offset;
  final int length;
}

@HostApi()
abstract class SmartApi {
  /// The picture, its longer side about [edge] at most. null if this phone can't read it.
  @async
  PixelData? pixels(PictureSource source, int edge);

  /// A JPEG of it, its longer side [size] at most; of the part [left], [top], [right], [bottom] (from 0 to 1) if given.
  @async
  Uint8List? jpeg(PictureSource source, int size, List<double>? part);

  PhoneState phoneState();

  /// null: the app was built without it
  PackedFile? model(String name);
}
