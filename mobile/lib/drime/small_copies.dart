import 'dart:io';

import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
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

  /// What Android adds to a name that is taken already
  static final _counter = RegExp(r' \(\d+\)$');

  final FreedAssetRepository _freed;
  final SmartApi _phone;

  SmallCopies(this._freed, {SmartApi? phone}) : _phone = phone ?? SmartApi();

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

  /// Into the phone's photos, once the original is gone. What Android calls it there; null if it did not take it.
  Future<({String id, int size})?> keep(SmallCopy copy) async {
    final size = await copy.file.length();
    final id = await _phone.save(copy.file.path, copy.name, copy.taken.millisecondsSinceEpoch, folder);
    await discard(copy);
    return id == null ? null : (id: id, size: size);
  }

  Future<void> discard(SmallCopy copy) async {
    if (copy.file.existsSync()) {
      await copy.file.delete();
    }
  }

  /// The original of these items in Drime is back: their small copies go, by the ID each has in the phone's photos. One
  /// that was edited in another app since then stays, as a photo of its own.
  Future<void> remove(Iterable<String> remoteIds) async {
    await _adopt();
    final copies = [
      for (final asset in await _freed.get(remoteIds))
        if (asset.copyId case final id?) SmallCopyFile(id: id, name: nameOf(asset.name)),
    ];
    if (copies.isNotEmpty) {
      final states = await _phone.removeCopies(copies, folder, false);
      await _freed.forgetCopies([
        for (final (index, state) in states.indexed)
          if (state != SmallCopyState.foreign && state != SmallCopyState.failed) copies[index].id,
      ]);
    }
    await _freed.forget(remoteIds);
  }

  /// Small copies beside an original that came back on another way, for example out of the phone's trash
  Future<void> tidy() async {
    final returned = await _freed.getReturned();
    if (returned.isNotEmpty) {
      await remove(returned);
    }
  }

  static String _stem(String name) {
    final dot = name.lastIndexOf('.');
    return (dot <= 0 ? name : name.substring(0, dot)).replaceFirst(_counter, '');
  }

  /// Small copies that no record names: of an earlier version, or from before the app was installed again. Name and date
  /// say whose it is. One that fits no photo in Drime, or several, is left alone.
  Future<void> _adopt() async {
    final known = await _freed.getCopyIds();
    final unknown = (await _phone.smallCopies(folder)).where((copy) => !known.contains(copy.id)).toList();
    if (unknown.isEmpty) {
      return;
    }
    final pictures = <String, List<({String id, String checksum, String name, DateTime taken})>>{};
    for (final picture in await _freed.getPictures()) {
      (pictures[_stem(picture.name)] ??= []).add(picture);
    }
    final found = <FreedAsset>[];
    for (final copy in unknown) {
      // (the counter comes last: "IMG_1 (Drime preview) (1).jpg")
      final name = '${_stem(copy.name).replaceFirst(marker, '')}.jpg';
      final taken = DateTime.fromMillisecondsSinceEpoch(copy.taken);
      final fitting = (pictures[_stem(name)] ?? const [])
          .where((picture) => picture.taken.difference(taken).inMilliseconds.abs() <= 2000)
          .toList();
      if (fitting case [final picture]) {
        found.add(
          FreedAsset(
            id: 'copy:${copy.id}',
            remoteId: picture.id,
            checksum: picture.checksum,
            name: name,
            takenAt: picture.taken,
            copyId: copy.id,
            copySize: copy.size,
          ),
        );
      }
    }
    await _freed.add(found);
  }
}
