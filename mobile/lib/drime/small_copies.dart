import 'dart:io';

import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/drime/catalog_rules.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:path_provider/path_provider.dart';

/// [folder]: where it goes, in the phone's storage
typedef SmallCopy = ({File file, String name, DateTime taken, String folder});

/// One that is on the phone, with the record of its photo
typedef HeldCopy = ({FreedAsset asset, SmallCopyState state});

/// The small copy that stays on the phone in place of a photo that is only in Drime, so that other apps still have
/// something to show and send. Like on the iPhone, it takes the place of the original: it lies in the same folder, so
/// that it stays in that album of the gallery. It has the marker of the iPhone app in its name: neither app takes it for a photo of its
/// own, shows it twice or backs it up.
class SmallCopies {
  static const marker = ' (Drime preview)';

  /// Names of small copies in a database query, also as other apps rename them (`_` stands for the space or the "_")
  static const namePattern = '%(Drime_preview)%';
  static const edge = 2048;

  /// The folder of the small copies whose photo's own folder is not to be had (`DCIM/` and this)
  static const folder = 'Fotos previews';
  static const _ownFolder = 'DCIM/$folder';

  /// Where an original comes back to when the folder it was in is not known
  static const _restored = 'DCIM/${BackupScope.savedFolder}';

  /// A generous guess of what a small copy takes
  static const _bytes = 1000000;

  /// In the name of a picture of an edit that stands beside the original
  static const _editedMark = ' (edited)';

  /// What Android adds to a name that is taken already
  static final _counter = RegExp(r' \(\d+\)$');

  final FreedAssetRepository _freed;
  final SmartApi _phone;

  SmallCopies(this._freed, {SmartApi? phone}) : _phone = phone ?? SmartApi();

  static String nameOf(String original) {
    final dot = original.lastIndexOf('.');
    return '${dot <= 0 ? original : original.substring(0, dot)}$marker.jpg';
  }

  static String editedNameOf(String original) {
    final dot = original.lastIndexOf('.');
    return '${dot <= 0 ? original : original.substring(0, dot)}$_editedMark.jpg';
  }

  Future<Directory> get _directory async =>
      Directory('${(await getTemporaryDirectory()).path}/small-copies').create(recursive: true);

  /// How many to make ready before their originals leave: they take room for that moment, at most a quarter of what is
  /// free
  Future<int> partSize() async => (await _phone.freeSpace() ~/ 4 ~/ _bytes).clamp(20, 500);

  /// The folder of the phone with the name of the one a photo was in, for a photo whose folder is only known by name.
  /// null: none to make of that name, or it is the folder of the small copies.
  static String? folderNamed(String? album) =>
      album == null || album.isEmpty || album == folder || album.contains('/') || album.startsWith('.')
      ? null
      : 'DCIM/$album';

  /// The folder of a photo on the phone, for another picture to take its place in. null: not to be had, or it is the
  /// folder of the small copies.
  Future<String?> folderOf(String localId) async {
    final found = await _phone.folderOf(localId);
    return found == _ownFolder ? null : found;
  }

  /// Removes what an app that was ended in the middle of its work left behind.
  Future<void> clearLeftovers() async {
    final old = DateTime.now().subtract(const Duration(days: 1));
    await for (final file in (await _directory).list()) {
      if (file.statSync().modified.isBefore(old)) {
        await file.delete(recursive: true);
      }
    }
  }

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
    return isMade
        ? (file: file, name: nameOf(asset.name), taken: asset.createdAt, folder: await folderOf(asset.id) ?? _ownFolder)
        : null;
  }

  /// The picture of a hidden photo that the app keeps for itself. null: this phone can't make one.
  Future<File?> forHidden(String localId, {bool isVideo = false}) async {
    final file = File('${(await _directory).path}/hidden-$localId.jpg');
    final isMade = await _phone.edit(
      PictureSource(localId: localId, isVideo: isVideo),
      PictureEdit(crop: const [0, 0, 1, 1], colors: const [], mirrored: false, rotation: 0),
      file.path,
      edge,
    );
    return isMade ? file : null;
  }

  /// The photo as it was edited in the app, which takes the place of the original in the same way. [edge]: how large at
  /// most; null: as it is. [folder]: that of the original ([folderOf])
  Future<SmallCopy> ofEdited(
    File picture, {
    required String name,
    required DateTime taken,
    String? folder,
    int? edge,
  }) async {
    final file = File('${(await _directory).path}/edited-${picture.uri.pathSegments.last}.jpg');
    final isMade =
        edge != null &&
        await _phone.edit(
          PictureSource(path: picture.path, isVideo: false),
          PictureEdit(crop: const [0, 0, 1, 1], colors: const [], mirrored: false, rotation: 0),
          file.path,
          edge,
        );
    if (!isMade) {
      await picture.copy(file.path);
    }
    return (file: file, name: nameOf(name), taken: taken, folder: folder ?? _ownFolder);
  }

  /// An original from Drime, as Restore Originals brings it back. Returns its ID in the phone's photos; null: Android did
  /// not take it. [folder]: where it was ([folderOf], [folderNamed])
  Future<String?> saveOriginal(File file, {required String name, required DateTime taken, String? folder}) =>
      _phone.save(file.path, name, taken.millisecondsSinceEpoch, folder ?? _restored);

  /// Puts the picture of an edit beside an original that is on the phone again, so that other apps show the photo as it
  /// was edited. It goes like a small copy when the photo is hidden or deleted, or edited anew.
  Future<void> keepBeside(
    File edited, {
    required String originalId,
    required String remoteId,
    required String checksum,
    required String name,
    required DateTime taken,
  }) async {
    final pictureName = editedNameOf(name);
    final copy = await ofEdited(edited, name: pictureName, taken: taken, folder: await folderOf(originalId));
    final kept = await keep(copy);
    if (kept == null) {
      return;
    }
    await _freed.add([
      FreedAsset(
        id: '${FreedAssetRepository.editPrefix}${kept.id}',
        remoteId: remoteId,
        checksum: checksum,
        name: pictureName,
        takenAt: taken,
        copyId: kept.id,
        copySize: kept.size,
      ),
    ]);
  }

  /// Off the phone again: the original stays after all.
  Future<void> takeBack(String id, String name) async {
    await _phone.removeCopies([SmallCopyFile(id: id, name: nameOf(name))], false);
  }

  /// Into the phone's photos, once the original is gone. What Android calls it there; null if it did not take it.
  Future<({String id, int size})?> keep(SmallCopy copy) async {
    final size = await copy.file.length();
    final id = await _phone.save(copy.file.path, copy.name, copy.taken.millisecondsSinceEpoch, copy.folder);
    await discard(copy);
    return id == null ? null : (id: id, size: size);
  }

  Future<void> discard(SmallCopy copy) async {
    if (copy.file.existsSync()) {
      await copy.file.delete();
    }
  }

  /// The small copies of these items in Drime that are on the phone now, and how it is with each. `unclear`: those of the
  /// items that a small copy may belong to, which fits another photo just as well.
  Future<({List<HeldCopy> copies, Set<String> unclear})> look(Iterable<String> remoteIds) async {
    await _adopt();
    final assets = (await _freed.get(remoteIds)).where((asset) => asset.copyId != null).toList();
    final states = assets.isEmpty ? const <SmallCopyState>[] : await _phone.copyStates(_files(assets));
    return (
      copies: [
        for (final (index, state) in states.indexed)
          if (state != SmallCopyState.gone) (asset: assets[index], state: state),
      ],
      unclear: _unclear.values.expand((ids) => ids).toSet().intersection(remoteIds.toSet()),
    );
  }

  static List<SmallCopyFile> _files(List<FreedAsset> assets) => [
    for (final asset in assets) SmallCopyFile(id: asset.copyId!, name: nameOf(asset.name)),
  ];

  /// Takes the small copies of these off the phone, by the ID each has in the phone's photos. Returns those that stay: one
  /// that was edited in another app is a photo of its own from now on, and one from before the app was installed again
  /// can go only when Android asked the person.
  ///
  /// With [trash] they go to the phone's trash, and [restore] brings them back.
  Future<List<FreedAsset>> remove(List<FreedAsset> assets, {bool trash = false}) async {
    if (assets.isEmpty) {
      return const [];
    }
    final states = await _phone.removeCopies(_files(assets), trash);
    if (!trash) {
      await _freed.forgetCopies([
        for (final (index, state) in states.indexed)
          if (state != SmallCopyState.foreign && state != SmallCopyState.failed) assets[index].copyId!,
      ]);
    }
    return [
      for (final (index, state) in states.indexed)
        if (state != SmallCopyState.removed && state != SmallCopyState.gone) assets[index],
    ];
  }

  /// Back from the phone's trash
  Future<void> restore(Iterable<String> remoteIds) async {
    final ids = [for (final asset in await _freed.get(remoteIds)) ?asset.copyId];
    if (ids.isNotEmpty) {
      await _phone.restoreCopies(ids);
    }
  }

  /// The originals of these items are on the phone again: their small copies go.
  Future<void> replaced(Iterable<String> remoteIds) async {
    await _adopt();
    await remove((await _freed.get(remoteIds)).where((asset) => asset.copyId != null).toList());
    await _freed.forget(remoteIds);
  }

  /// Small copies beside an original that came back on another way, for example out of the phone's trash
  Future<void> tidy() async {
    _unclear.clear();
    await _adopt();
    final returned = await _freed.getReturned();
    if (returned.isNotEmpty) {
      await replaced(returned);
    }
  }

  /// Small copies whose original is nowhere any more count as photos, so that the last picture of one can be seen. [gone]:
  /// what Drime does not have any more. [knowsAll]: a small copy that belongs to no photo is none of a hidden one. Comes
  /// after [tidy]. true: the photos of the phone have to be read again as a whole.
  Future<bool> showAlone({required Set<String> gone, required bool knowsAll}) async => _phone.showCopies([
    ...await _freed.getAlone(gone),
    if (knowsAll)
      for (final MapEntry(key: id, value: photos) in _unclear.entries)
        if (photos.isEmpty) id,
  ]);

  /// Whether this file of the phone is all that is left of its photo: a small copy counts as a photo only then.
  static bool isAlone(String name) => CatalogRules.copiedName(name) != null;

  static String _stem(String name) {
    final dot = name.lastIndexOf('.');
    return (dot <= 0 ? name : name.substring(0, dot)).replaceFirst(_counter, '');
  }

  /// Small copies without a record, looked at since the last [tidy] → the items they fit: none, or several
  final _unclear = <String, List<String>>{};

  /// Small copies that no record names: of an earlier version, or from before the app was installed again. Name and date
  /// say whose it is. One that fits no photo in Drime, or several, is left alone.
  Future<void> _adopt() async {
    final known = await _freed.getCopyIds();
    final unknown = (await _phone.smallCopies())
        .where((copy) => !known.contains(copy.id) && !_unclear.containsKey(copy.id))
        .toList();
    if (unknown.isEmpty) {
      return;
    }
    final pictures = <String, List<({String id, String checksum, String name, DateTime taken, bool isTrashed})>>{};
    for (final picture in await _freed.getPictures()) {
      (pictures[_stem(picture.name)] ??= []).add(picture);
    }
    final found = <FreedAsset>[];
    for (final copy in unknown) {
      // (the counter comes last: "IMG_1 (Drime preview) (1).jpg")
      final stem = _stem(copy.name).replaceFirst(marker, '');
      final taken = DateTime.fromMillisecondsSinceEpoch(copy.taken);
      List<({String id, String checksum, String name, DateTime taken, bool isTrashed})> fittingFor(String stem) => [
        for (final picture in pictures[_stem('$stem.jpg')] ?? const [])
          if (picture.taken.difference(taken).inMilliseconds.abs() <= 2000) picture,
      ];
      var fitting = fittingFor(stem);
      // (a photo of its own can end like that too, so the name as it is comes first)
      final isEdit = fitting.isEmpty && stem.endsWith(_editedMark);
      if (isEdit) {
        fitting = fittingFor(stem.substring(0, stem.length - _editedMark.length));
      }
      if (fitting case [final picture] when !picture.isTrashed) {
        found.add(
          FreedAsset(
            id: '${isEdit ? FreedAssetRepository.editPrefix : FreedAssetRepository.copyPrefix}${copy.id}',
            remoteId: picture.id,
            checksum: picture.checksum,
            name: '$stem.jpg',
            takenAt: picture.taken,
            copyId: copy.id,
            copySize: copy.size,
          ),
        );
      } else {
        _unclear[copy.id] = [for (final picture in fitting) picture.id];
      }
    }
    await _freed.add(found);
  }
}
