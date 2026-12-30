import 'dart:io';

import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:path_provider/path_provider.dart';

typedef SmallCopy = ({File file, String name, DateTime taken});

/// The small copy that stays on the phone in place of a photo that is only in Drime, so that other apps still have
/// something to show and send. It has the marker of the iPhone app in its name: neither app takes it for a photo of its
/// own, shows it twice or backs it up.
class SmallCopies {
  static const marker = ' (Drime preview)';
  static const folder = 'Fotos previews';
  static const edge = 2048;

  final SmartApi _phone;

  SmallCopies({SmartApi? phone}) : _phone = phone ?? SmartApi();

  static String nameOf(String original) {
    final dot = original.lastIndexOf('.');
    return '${dot <= 0 ? original : original.substring(0, dot)}$marker.jpg';
  }

  Future<Directory> get _directory async =>
      Directory('${(await getTemporaryDirectory()).path}/small-copies').create(recursive: true);

  /// Made while the original is still there. null for a video, and for what this phone can't read.
  Future<SmallCopy?> make(LocalAsset asset) async {
    if (asset.type != AssetType.image) {
      return null;
    }
    final file = File('${(await _directory).path}/${asset.id}.jpg');
    final isMade = await _phone.edit(
      PictureSource(localId: asset.id, isVideo: false),
      PictureEdit(crop: const [0, 0, 1, 1], colors: const [], mirrored: false, rotation: 0),
      file.path,
      edge,
    );
    return isMade ? (file: file, name: nameOf(asset.name), taken: asset.createdAt) : null;
  }

  /// Into the phone's photos, once the original is gone
  Future<void> keep(SmallCopy copy) async {
    await _phone.save(copy.file.path, copy.name, copy.taken.millisecondsSinceEpoch, folder);
    await discard(copy);
  }

  Future<void> discard(SmallCopy copy) async {
    if (copy.file.existsSync()) {
      await copy.file.delete();
    }
  }

  /// The original is back. One that was edited in another app since then stays, as a photo of its own.
  Future<void> remove(String original) => _phone.removeOwn(nameOf(original), folder);
}
