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

/// Where a picture is: a photo or video of this phone, a file, a picture file as bytes, or a video at an address
class PictureSource {
  const PictureSource({this.localId, this.isVideo = false, this.path, this.bytes, this.url, this.headers});

  final String? localId;
  final bool isVideo;
  final String? path;
  final Uint8List? bytes;
  final String? url;
  final Map<String, String>? headers;
}

/// What the editor does to a photo, in this order
class PictureEdit {
  const PictureEdit({required this.crop, required this.colors, required this.mirrored, required this.rotation});

  /// Left, top, right and bottom of what stays, from 0 to 1
  final List<double> crop;

  /// A colour matrix as Android and Flutter know it: 4 rows of 5. Empty: the colours stay.
  final List<double> colors;

  /// Left and right change places
  final bool mirrored;

  /// Clockwise: 0, 90, 180 or 270
  final int rotation;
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

  /// Writes the edited photo as a JPEG to [path], with date, place and camera of the original; its longer side [edge] at
  /// most, if given. false: can't be read.
  @async
  bool edit(PictureSource source, PictureEdit edit, String path, int? edge);

  /// Puts a copy of a file into the phone's photos, in the folder [folder] of DCIM, with its name and the time it was
  /// taken. Returns its ID there, or null for a kind of file Android does not take as a photo or video.
  @async
  String? save(String path, String name, int taken, String folder);

  /// Removes files that this app itself put into [folder] of DCIM under this name.
  @async
  void removeOwn(String name, String folder);

  /// Space left for photos, in bytes
  int freeSpace();

  PhoneState phoneState();

  /// null: the app was built without it
  PackedFile? model(String name);
}
