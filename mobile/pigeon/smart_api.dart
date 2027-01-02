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
  const PixelData({required this.width, required this.height, required this.bytes, this.hasCode});

  final int width;
  final int height;
  final Uint8List bytes;

  /// Whether there is a QR code on it; null if nobody could look
  final bool? hasCode;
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
  const PhoneState({required this.isCharging, required this.isSaving, required this.isHot, required this.isOpen});

  final bool isCharging;

  /// Battery saver is on
  final bool isSaving;
  final bool isHot;

  /// The app is in front
  final bool isOpen;
}

/// A file inside the app's package that is not compressed
class PackedFile {
  const PackedFile({required this.path, required this.offset, required this.length});

  final String path;
  final int offset;
  final int length;
}

/// A QR code: what it says, and x and y in pixels of the middles of its marks bottom left, top left and top right
class PictureCode {
  const PictureCode({required this.text, required this.points});

  final String text;
  final List<double> points;
}

/// A small copy in the phone's photos (`SmallCopies`), and the name the app gave it
class SmallCopyFile {
  const SmallCopyFile({required this.id, required this.name, this.size = 0, this.taken = 0});

  final String id;
  final String name;
  final int size;
  final int taken;
}

enum SmallCopyState {
  /// As the app saved it, and the app may remove it
  own,

  /// The same, but the app was installed again since: Android asks the person first
  foreign,

  /// Another app wrote over it. That is somebody's work, and only there.
  edited,

  /// Not there any more, or no small copy of that name
  gone,

  /// Removed just now
  removed,

  /// Android did not let it go
  failed,
}

@HostApi()
abstract class SmartApi {
  /// The picture, its longer side about [edge] at most. null if this phone can't read it.
  @async
  PixelData? pixels(PictureSource source, int edge);

  /// A JPEG of it, its longer side [size] at most; of the part [left], [top], [right], [bottom] (from 0 to 1) if given.
  @async
  Uint8List? jpeg(PictureSource source, int size, List<double>? part);

  /// The QR codes on a picture, given as red, green, blue and alpha of every pixel
  @async
  List<PictureCode> codes(Uint8List pixels, int width, int height);

  /// Writes the edited photo as a JPEG to [path], with date, place and camera of the original; its longer side [edge] at
  /// most, if given. false: can't be read.
  @async
  bool edit(PictureSource source, PictureEdit edit, String path, int? edge);

  /// The picture in the form in which it is shared, written into [folder] with only those details that may go along; as a
  /// JPEG if [compatible]. Returns the file, [path] itself if nothing has to change, or null if it can't be done.
  @async
  String? sharePicture(String path, String folder, bool location, bool captions, bool compatible);

  /// Writes the video to [target] as H.264 in an MP4, which opens everywhere.
  @async
  bool shareVideo(String path, String target);

  /// Puts a copy of a file into the phone's photos, in [folder] of its storage (such as "DCIM/Camera"), with its name
  /// and the time it was taken. Returns its ID there, or null for a kind of file Android does not take as a photo or
  /// video.
  @async
  String? save(String path, String name, int taken, String folder);

  /// The folder of this photo, as [save] takes it. null: the photo is not there, or apps can't put pictures into it.
  @async
  String? folderOf(String id);

  /// The small copies in DCIM and Pictures, whoever saved them; `name` is what each is called there.
  @async
  List<SmallCopyFile> smallCopies();

  /// How it is with each of these [copies], in the same order
  @async
  List<SmallCopyState> copyStates(List<SmallCopyFile> copies);

  /// Removes those of [copies] that are `own`, into the phone's trash if [trash]. One that is `edited` is made a photo of
  /// its own. What became of each, in the same order.
  @async
  List<SmallCopyState> removeCopies(List<SmallCopyFile> copies, bool trash);

  /// Out of the phone's trash again, as far as the app put them there. Returns the IDs of those that are back.
  @async
  List<String> restoreCopies(List<String> ids);

  /// Small copies whose original is nowhere any more: from now on these [ids], and no others, count as photos of the
  /// phone. true: that is news, and the phone has to be read again as a whole.
  @async
  bool showCopies(List<String> ids);

  /// Space left for photos, in bytes
  int freeSpace();

  /// Onto the clipboard, marked as a secret: Android does not show it, and keyboards do not keep it
  void copySecret(String text);

  PhoneState phoneState();

  /// Android's ID for this app on this phone. It stays when the app is installed again.
  String? androidId();

  /// null: the app was built without it
  PackedFile? model(String name);
}
