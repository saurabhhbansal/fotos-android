import 'package:crypto/crypto.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/phone_files.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';

/// What became of a merge: how many copies went, and how many groups were left alone because a file is no longer the same
/// or can't be read
typedef MergeResult = ({int gone, int changed, int unread});

/// The same photo or video more than once on this phone, for example in the camera folder and in that of a messenger
class PhoneCopies {
  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;
  final AssetService _assets;
  final PhoneFiles _files;
  final NativeSyncApi _native;

  const PhoneCopies(this._localAssets, this._storage, this._assets, this._files, this._native);

  /// The one to keep comes first: one in a folder that is backed up, then a favorite, then what the camera saved, then the
  /// oldest.
  Future<List<List<PhoneCopy>>> find() async {
    await _readTwins();
    final groups = await _localAssets.getCopies();
    int rank(PhoneCopy copy) =>
        (copy.isBackedUp ? 4 : 0) + (copy.asset.isFavorite ? 2 : 0) + (copy.folders.contains('Camera') ? 1 : 0);
    for (final group in groups) {
      group.sort((a, b) {
        final ranks = rank(b) - rank(a);
        return ranks != 0 ? ranks : a.asset.createdAt.compareTo(b.asset.createdAt);
      });
    }
    return groups;
  }

  /// The backup reads the photos of its own folders only. Here those of the others count too, as far as another file has
  /// the same size.
  Future<void> _readTwins() async {
    await _files.read(await _localAssets.getUnreadTwins());
  }

  /// The files to keep whose photo would leave the backup if only they stayed: their folder is not
  /// backed up, that of another copy is, and Drime does not have the photo yet.
  Future<Set<String>> outsideBackup(List<({String keep, List<String> remove})> groups) async {
    final copies = {
      for (final group in await _localAssets.getCopies())
        for (final copy in group) copy.asset.id: copy,
    };
    final wanted = {
      for (final (:keep, :remove) in groups)
        if (copies[keep] case final kept? when !kept.isBackedUp && remove.any((id) => copies[id]?.isBackedUp ?? false))
          keep: kept.asset.checksum!,
    };
    final inDrime = await _localAssets.getInDrime(wanted.values);
    return {
      for (final MapEntry(key: id, value: checksum) in wanted.entries)
        if (!inDrime.contains(checksum)) id,
    };
  }

  /// Every group: what stays, and what goes to the phone's trash. All files are read again before: only what is the same
  /// to the last byte goes, and only while both are still the files that were read, because reading many takes a while.
  /// What stays is a favorite if one of them was. Android asks the person before anything goes, who can say no.
  Future<MergeResult> merge(List<({String keep, List<String> remove})> groups) async {
    var unread = 0;
    var changed = 0;
    final same = <({String keep, SeenFile kept, List<({String id, SeenFile file})> copies})>[];
    for (final (:keep, :remove) in groups) {
      final wanted = await _read(keep);
      if (wanted == null) {
        unread++;
        continue;
      }
      final copies = <({String id, SeenFile file})>[];
      var isUnread = false;
      for (final id in remove.where((id) => id != keep)) {
        final copy = await _read(id);
        isUnread |= copy == null;
        if (copy != null && copy.hash == wanted.hash) {
          copies.add((id: id, file: copy.file));
        }
      }
      if (copies.isNotEmpty) {
        same.add((keep: keep, kept: wanted.file, copies: copies));
      } else {
        isUnread ? unread++ : changed++;
      }
    }
    final favorites = await _localAssets.getFavorites([
      for (final group in same) ...[group.keep, for (final copy in group.copies) copy.id],
    ]);
    final going = <String>[];
    for (final group in same) {
      final copies = [
        if (await _isUnchanged(group.kept))
          for (final copy in group.copies)
            if (await _isUnchanged(copy.file)) copy.id,
      ];
      if (copies.isEmpty ||
          !favorites.contains(group.keep) && copies.any(favorites.contains) && !await _like(group.keep)) {
        changed++;
      } else {
        going.addAll(copies);
      }
    }
    return (gone: await _assets.deleteLocal(going), changed: changed, unread: unread);
  }

  Future<bool> _like(String id) async {
    final asset = await _localAssets.get(id);
    return asset != null && await _native.setFavorites([if (!asset.isVideo) id], [if (asset.isVideo) id], true);
  }

  Future<({SeenFile file, String hash})?> _read(String id) async {
    final file = await _storage.getFileForAsset(id);
    if (file == null) {
      return null;
    }
    final seen = await DrimeProof.look(file.path);
    return seen.size < 0 ? null : (file: seen, hash: '${await sha256.bind(file.openRead()).first}');
  }

  static Future<bool> _isUnchanged(SeenFile file) async => await DrimeProof.look(file.path) == file;
}
