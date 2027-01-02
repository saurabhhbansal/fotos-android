import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/small_copies.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

final cleanupServiceProvider = Provider<CleanupService>((ref) {
  final Drift(localAssetRepository: localAssets, freedAssetRepository: freed) = ref.watch(driftProvider);
  return CleanupService(
    localAssets,
    ref.watch(assetMediaRepositoryProvider),
    DrimeProof(localAssets, ref.watch(storageRepositoryProvider)),
    ref.watch(smallCopiesProvider),
    freed,
    isRestoring: () async => (await ref.read(restoreProvider.future))?.state.isActive ?? false,
  );
});

class CleanupService {
  static final _log = Logger('CleanupService');
  static final int _deleteBatchSize = CurrentPlatform.isAndroid ? 2000 : 10000;

  final LocalAssetRepository _localAssetRepository;
  final AssetMediaRepository _assetMediaRepository;

  final DrimeProof _proof;
  final SmallCopies _smallCopies;
  final FreedAssetRepository _freed;

  /// Loads the picture of an item in Drime as the editor left it.
  final Future<File> Function(String remoteId) _edited;

  /// Loads the original of an item in Drime.
  final Future<File> Function(String remoteId) _original;

  /// Keeps the small pictures of items in Drime on this phone and says which of them are kept.
  final Future<Set<String>> Function(List<String> remoteIds) _keepPreviews;

  /// Keeps a picture of a hidden photo in the app.
  final Future<void> Function(String remoteId, File picture) _keepPicture;

  /// While originals are being restored nothing leaves this phone, also not while the restore is paused.
  final Future<bool> Function() _isRestoring;

  /// Does Drime answer?
  final Future<bool> Function() _isReachable;

  static const _restoring = 'Originals are being restored. Nothing was removed from this phone.';
  static const _unreachable = 'Drime can’t be reached. Nothing was removed from this phone.';

  const CleanupService(
    this._localAssetRepository,
    this._assetMediaRepository,
    this._proof,
    this._smallCopies,
    this._freed, {
    this._edited = _loadEdited,
    this._original = _loadOriginal,
    this._keepPreviews = _storePreviews,
    this._keepPicture = _handOver,
    this._isRestoring = _never,
    this._isReachable = _askDrime,
  });

  static Future<bool> _never() async => false;
  static Future<bool> _askDrime() => DrimeService.instance.isReachable();

  static Future<Set<String>> _storePreviews(List<String> remoteIds) async =>
      (await DrimeService.instance.offlinePictures(remoteIds, keep: true)).kept;

  static Future<void> _handOver(String remoteId, File picture) => DrimeService.instance.keepPicture(remoteId, picture);

  static Future<File> _loadEdited(String remoteId) => _load(remoteId, isEdited: true);
  static Future<File> _loadOriginal(String remoteId) => _load(remoteId, isEdited: false);

  static Future<File> _load(String remoteId, {required bool isEdited}) async {
    final folder = Directory('${(await getTemporaryDirectory()).path}/small-copies');
    final file = File(
      '${(await folder.create(recursive: true)).path}/${isEdited ? 'as-edited' : 'original'}-$remoteId',
    );
    await DrimeService.instance.download(remoteId, file, isEdited: isEdited);
    return file;
  }

  /// Removes from this phone what stays in Drime: only files that Drime has just confirmed byte for byte. The rest is
  /// left alone. `kept`: how many that were. A small copy of each photo takes its place, and a photo this phone can't
  /// make one of is kept as well. Videos go without one, once their preview is kept. [leaveCopies] is off for what is
  /// being deleted: nothing is to stand for it.
  ///
  /// Throws a [DrimeException] while originals are being restored; Hide waits for that without a word. [onFreed] is told
  /// how much room the files that went took, less that of the small copies.
  ///
  /// Drime is asked once more right before each part goes. If it can't be reached then, nothing of the part goes: throws a
  /// [DrimeException] when nothing went before either, otherwise the rest is `kept`.
  ///
  /// [onProven] is told which ones Drime confirmed, before they go.
  ///
  /// A hidden photo goes only with [trash] off, as Hide does it: the phone's trash can be seen, and so can a small copy.
  /// It goes for good and leaves none. The app keeps a picture of it before; [onUnpictured] is told of those it could not
  /// make one of, which stay. Without [trash] nothing goes that is not hidden, or not any more.
  Future<({int deleted, int kept})> removeStoredInDrime(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
    void Function(int done, int total)? progress,
    bool Function()? isCancelled,
    bool trash = true,
    bool leaveCopies = true,
    void Function(Set<String> localIds)? onProven,
    void Function(Set<String> localIds)? onUnpictured,
    void Function(int bytes)? onFreed,
  }) async {
    if (await _isRestoring()) {
      if (trash) {
        throw const DrimeException(0, _restoring);
      }
      return (deleted: 0, kept: localIds.length);
    }
    final proven = await _proof.proven(
      localIds,
      uploaded: uploaded,
      progress: progress,
      isCancelled: isCancelled,
      // Free Up Space loads nothing to check it; what Hide takes off the phone is worth the download
      readBack: !trash,
    );
    onProven?.call(proven.keys.toSet());
    if (isCancelled?.call() ?? false) {
      return (deleted: 0, kept: 0);
    }
    // without a connection nothing is confirmed, and that is not for the photos to answer for
    if (trash && proven.isEmpty && localIds.isNotEmpty && !await _isReachable()) {
      throw const DrimeException(0, _unreachable);
    }
    if (!trash) {
      final unpictured = <String>{};
      for (final MapEntry(key: id, value: file) in proven.entries.toList()) {
        if (isCancelled?.call() ?? false) {
          return (deleted: 0, kept: 0);
        }
        if (!await _keepHiddenPicture(id, file.remoteId)) {
          unpictured.add(id);
          proven.remove(id);
        }
      }
      onUnpictured?.call(unpictured);
    }
    final confirmed = proven.length;
    final (:deleted, :kept) = trash && leaveCopies
        ? await _replace(proven, isCancelled: isCancelled, onFreed: onFreed)
        : await _takeOff(proven, trash: trash, isCancelled: isCancelled, onFreed: onFreed);
    return (deleted: deleted, kept: localIds.length - confirmed + kept);
  }

  /// Removes files that Drime confirmed earlier, as Optimize Storage keeps them. Drime is asked once more right before
  /// they go, as in [removeStoredInDrime].
  Future<({int deleted, int kept})> removeProven(
    Map<String, ProvenFile> proven, {
    void Function(int bytes)? onFreed,
  }) async {
    if (await _isRestoring()) {
      throw const DrimeException(0, _restoring);
    }
    return _replace(Map.of(proven), onFreed: onFreed);
  }

  /// Takes originals off the phone and leaves nothing in their place: into its trash, or for good as Hide does. `kept`:
  /// how many of [proven] are still on this phone.
  Future<({int deleted, int kept})> _takeOff(
    Map<String, ProvenFile> proven, {
    required bool trash,
    bool Function()? isCancelled,
    void Function(int bytes)? onFreed,
  }) async {
    var deleted = 0;
    for (final part in proven.keys.toList().slices(_deleteBatchSize)) {
      final same = await _stillTrue(part, proven, isFirst: deleted == 0, trash: trash);
      if (same == null) {
        break;
      }
      final gone = (await _remove(same, proven, trash: trash)).gone;
      deleted += gone.length;
      onFreed?.call(_sizeOf(gone, proven));
      if (gone.isEmpty && same.isNotEmpty) {
        // somebody said no: not asked again for the next part
        break;
      }
    }
    return (deleted: deleted, kept: proven.length - deleted);
  }

  /// Those of [proven] whose small picture is kept on this phone now.
  Future<Set<String>> _previewed(Map<String, ProvenFile> proven) async {
    var kept = const <String>{};
    try {
      kept = await _keepPreviews({for (final file in proven.values) file.remoteId}.toList());
    } catch (error, stack) {
      _log.warning('The previews could not be kept', error, stack);
    }
    return {
      for (final MapEntry(:key, :value) in proven.entries)
        if (kept.contains(value.remoteId)) key,
    };
  }

  /// What the locked folder shows of it while Drime can't be reached
  Future<bool> _keepHiddenPicture(String localId, String remoteId) async {
    try {
      final asset = await _localAssetRepository.getById(localId);
      final isEdited = (await _freed.getEdited([remoteId])).isNotEmpty;
      final picture = isEdited
          ? await _edited(remoteId)
          : asset == null
          ? null
          : await _smallCopies.forHidden(localId, isVideo: asset.type == AssetType.video);
      if (picture == null) {
        return false;
      }
      await _keepPicture(remoteId, picture);
      return true;
    } catch (error, stack) {
      _log.warning('No picture of a hidden photo could be kept', error, stack);
      return false;
    }
  }

  /// Unhide: what Hide took off this phone comes back, of photos that are shown again: the original as it was, or the small
  /// copy that stood for it. Returns how many are still to come. A photo that never was here stays in Drime only.
  Future<int> returnUnhidden() async {
    final waiting = await _freed.getUnhidden();
    var left = 0;
    final done = <String>{};
    for (final asset in waiting) {
      // (several files of this phone can have been the same photo: it comes once)
      if (done.contains(asset.remoteId)) {
        continue;
      }
      try {
        final isBack = switch (asset.hidden!) {
          HiddenForm.original => await _returnOriginal(asset),
          HiddenForm.smallCopy => await _returnSmallCopy(asset),
        };
        if (!isBack) {
          left++;
          continue;
        }
        done.add(asset.remoteId);
      } catch (error, stack) {
        _log.warning('A photo did not come back', error, stack);
        left++;
      }
    }
    return left;
  }

  Future<bool> _returnOriginal(FreedAsset asset) async {
    if ((await _localAssetRepository.getIdsByChecksums([asset.checksum])).isEmpty) {
      final file = await _original(asset.remoteId);
      try {
        final hash = base64Encode((await sha256.bind(file.openRead()).first).bytes);
        if (hash != asset.checksum ||
            await _smallCopies.saveOriginal(
                  file,
                  name: asset.name,
                  taken: asset.takenAt,
                  folder: SmallCopies.folderNamed(asset.albumName),
                ) ==
                null) {
          return false;
        }
      } finally {
        if (file.existsSync()) {
          await file.delete();
        }
      }
    }
    await _freed.forget([asset.remoteId]);
    return true;
  }

  Future<bool> _returnSmallCopy(FreedAsset asset) async {
    if (asset.copyId == null && (await _localAssetRepository.getIdsByChecksums([asset.checksum])).isEmpty) {
      final isEdited = (await _freed.getEdited([asset.remoteId])).isNotEmpty;
      if (!await _copyFromDrime(asset, isEdited: isEdited, edge: isEdited ? null : SmallCopies.edge)) {
        return false;
      }
    }
    await _freed.endHidden(asset.remoteId);
    return true;
  }

  /// Puts the small copy of a photo that is not on this phone back, from the file in Drime. false: Android did not take it.
  Future<bool> _copyFromDrime(FreedAsset asset, {required bool isEdited, required int? edge}) async {
    final picture = isEdited ? await _edited(asset.remoteId) : await _original(asset.remoteId);
    try {
      final copy = await _smallCopies.ofEdited(
        picture,
        name: asset.name,
        taken: asset.takenAt,
        folder: SmallCopies.folderNamed(asset.albumName),
        edge: edge,
      );
      final kept = await _smallCopies.keep(copy);
      if (kept == null) {
        return false;
      }
      await _freed.setCopy(asset.id, kept);
      return true;
    } finally {
      if (picture.existsSync()) {
        await picture.delete();
      }
    }
  }

  /// Makes the small copies that are missing: the app ended before they were saved, or the phone had no room for them.
  /// They come from Drime, so only when that costs nothing.
  Future<void> makeMissingCopies({int limit = 200}) async {
    if (await _isRestoring()) {
      return;
    }
    var due = (await _freed.getCopyDue()).take(limit).toList();
    due = await _withoutCopy(due);
    final edited = await _freed.getEdited([for (final asset in due) asset.remoteId]);
    var failedInRow = 0;
    for (final asset in due) {
      var isMade = false;
      try {
        isMade = await _copyFromDrime(asset, isEdited: edited.contains(asset.remoteId), edge: SmallCopies.edge);
      } catch (error, stack) {
        _log.warning('A missing small copy could not be made', error, stack);
      }
      failedInRow = isMade ? 0 : failedInRow + 1;
      // no room, or no connection
      if (failedInRow == 3) {
        return;
      }
    }
  }

  /// Those of [due] that have no small copy on the phone. One that was saved before the app could note it gets its place in
  /// the record, instead of a second one beside it.
  Future<List<FreedAsset>> _withoutCopy(List<FreedAsset> due) async {
    if (due.isEmpty) {
      return due;
    }
    final found = {
      for (final (:asset, :state) in (await _smallCopies.look([for (final asset in due) asset.remoteId])).copies)
        if (asset.id.startsWith(FreedAssetRepository.copyPrefix) && state != SmallCopyState.edited)
          asset.remoteId: asset,
    };
    final missing = <FreedAsset>[];
    for (final asset in due) {
      if (found.remove(asset.remoteId) case final copy?) {
        await _freed.remove([copy.id]);
        await _freed.setCopy(asset.id, (id: copy.copyId!, size: copy.copySize ?? 0));
      } else {
        missing.add(asset);
      }
    }
    return missing;
  }

  /// null: Drime can't be asked now.
  Future<List<String>?> _stillTrue(
    Iterable<String> ids,
    Map<String, ProvenFile> proven, {
    required bool isFirst,
    required bool trash,
  }) async {
    try {
      final same = await _proof.stillTrue(ids, proven);
      // (a restore can have started while many were compared)
      if (await _isRestoring()) {
        return null;
      }
      // (it can have been hidden or shown while the others were compared)
      final hidden = await _localAssetRepository.getHidden(same);
      return same.where((id) => hidden.contains(id) != trash).toList();
    } on DrimeException catch (error, stack) {
      _log.warning('Drime could not be asked before the removal', error, stack);
      if (isFirst) {
        // (why it must not leave is not that Drime can't be reached)
        throw error.status == DrimeException.unknownCloud ? error : DrimeException(error.status, _unreachable);
      }
      return null;
    }
  }

  /// Takes files off this phone, and keeps a record of those that went. The record is written first, so that it is there
  /// even if the app ends in between. [copyDue]: those that are to get a small copy. `hidden`: those of them that were
  /// hidden while Android asked.
  Future<({Set<String> gone, Set<String> hidden})> _remove(
    List<String> ids,
    Map<String, ProvenFile> proven, {
    required bool trash,
    Set<String> copyDue = const {},
  }) async {
    if (ids.isEmpty) {
      return (gone: const <String>{}, hidden: const <String>{});
    }
    final form = trash ? null : HiddenForm.original;
    final records = [
      for (final asset in await _freed.describe({for (final id in ids) id: proven[id]!.remoteId}))
        copyDue.contains(asset.id) ? asset.withCopyDue() : asset,
    ];
    _leaving.addAll(ids);
    try {
      final ahead = await _freed.addAhead(records, hidden: form);
      // (if this throws nobody knows what went: [settle] finds out)
      final gone = (await _assetMediaRepository.deleteAll(ids, trash: trash)).toSet();
      await _freed.remove(ahead.difference(gone));
      var hidden = const <String>{};
      if (gone.isNotEmpty) {
        hidden = await _localAssetRepository.getHidden(gone);
        await _freed.add(records.where((asset) => gone.contains(asset.id)), hidden: form);
        await _localAssetRepository.deleteAssets(gone.toList());
      }
      return (gone: gone, hidden: hidden);
    } finally {
      _leaving.removeAll(ids);
    }
  }

  /// Files Android is being asked about now
  static final _leaving = <String>{};

  /// What [_remove] noted ahead and never finished, because the app ended or Android failed: a file that is still here did
  /// not leave, and its record goes. Else the photo would count as taken by the app once the person deletes it themselves.
  /// Comes after the phone's photos were read, and before anything relies on the records.
  Future<void> settle() => _freed.dropStillHere(except: _leaving);

  /// Takes originals off the phone into its trash and leaves a small copy of each photo. The small copies are made first,
  /// but only get their place when the original went: Android asks the person, who can say no. Oldest first: the phone's
  /// "recent" views and other apps sort by when a photo was added, and showed the copies shuffled. `kept`: how many of
  /// [proven] are still on this phone.
  Future<({int deleted, int kept})> _replace(
    Map<String, ProvenFile> proven, {
    bool Function()? isCancelled,
    void Function(int bytes)? onFreed,
  }) async {
    var deleted = 0;
    var kept = 0;
    final assets = {for (final id in proven.keys) id: await _localAssetRepository.getById(id)};
    // videos go without a small copy, so one only leaves once its preview is kept
    final previewed = await _previewed({
      for (final MapEntry(:key, :value) in proven.entries)
        if (assets[key]?.type == AssetType.video) key: value,
    });
    final oldestFirst = proven.keys.sorted((a, b) {
      final order = (assets[a]?.createdAt ?? DateTime(0)).compareTo(assets[b]?.createdAt ?? DateTime(0));
      return order != 0 ? order : a.compareTo(b);
    });
    final remoteIds = [for (final file in proven.values) file.remoteId];
    final edited = await _freed.getEdited(remoteIds);
    // a picture of an edit that stands beside the original: the new small copy takes its place
    final beside = (await _freed.get(
      remoteIds,
    )).where((asset) => asset.id.startsWith(FreedAssetRepository.editPrefix) && asset.copyId != null);
    // (they need room for a moment, which is what is short here)
    for (final part in oldestFirst.slices(await _smallCopies.partSize())) {
      final copies = <String, SmallCopy>{};
      var gone = const <String>{};
      var hidden = const <String>{};
      try {
        final ready = <String>[];
        for (final id in part) {
          if (isCancelled?.call() ?? false) {
            return (deleted: deleted, kept: kept);
          }
          final asset = assets[id];
          final remoteId = proven[id]!.remoteId;
          final copy = asset == null ? null : await _smallCopy(asset, edited.contains(remoteId) ? remoteId : null);
          if (copy != null) {
            copies[id] = copy;
          }
          if (copy != null || previewed.contains(id)) {
            ready.add(id);
          }
        }
        final same = await _stillTrue(ready, proven, isFirst: deleted == 0, trash: true);
        if (same == null) {
          return (deleted: deleted, kept: proven.length - deleted);
        }
        if (isCancelled?.call() ?? false) {
          return (deleted: deleted, kept: kept);
        }
        kept += part.length - same.length;
        if (same.isEmpty) {
          continue;
        }
        (:gone, :hidden) = await _remove(same, proven, trash: true, copyDue: copies.keys.toSet());
        deleted += gone.length;
        onFreed?.call(_sizeOf(gone, proven));
      } finally {
        // also when something failed: what was made is not left in the app's cache
        for (final MapEntry(key: id, value: copy) in copies.entries) {
          if (!gone.contains(id) || hidden.contains(id)) {
            await _smallCopies.discard(copy);
          } else if (await _smallCopies.keep(copy) case final kept?) {
            await _freed.setCopy(id, kept);
            onFreed?.call(-kept.size);
            final old = beside.where((asset) => asset.remoteId == proven[id]!.remoteId).toList();
            if (old.isNotEmpty) {
              await _smallCopies.remove(old);
            }
          }
        }
      }
      if (gone.isEmpty) {
        break;
      }
    }
    return (deleted: deleted, kept: kept);
  }

  static int _sizeOf(Set<String> ids, Map<String, ProvenFile> proven) =>
      ids.fold(0, (sum, id) => sum + proven[id]!.file.size);

  /// After an edit: the edited picture takes the place of the photo in the phone's gallery, so that every app shows and
  /// sends that one. The original goes to the phone's trash, once Drime has confirmed its copy; Android asks the person.
  /// false: it could not, or somebody said no, and the original is still there. null: the photo is not on this phone.
  Future<bool?> showEdited(RemoteAsset asset) async {
    final localIds = await _localAssetRepository.getIdsByChecksums([?asset.checksum]);
    final before = (await _smallCopies.look([asset.id])).copies;
    if (localIds.isEmpty && before.isEmpty) {
      return null;
    }
    final proven = await _proof.proven(localIds);
    if (proven.length != localIds.length) {
      return false;
    }
    final folder = await _smallCopies.folderOf(localIds.firstOrNull ?? before.first.asset.copyId!);
    final picture = await _edited(asset.id);
    try {
      final copy = await _smallCopies.ofEdited(picture, name: asset.name, taken: asset.createdAt, folder: folder);
      if (localIds.isEmpty) {
        return await _exchange(before, copy);
      }
      final same = await _stillTrue(localIds, proven, isFirst: true, trash: true);
      if (same == null || same.length != localIds.length) {
        await _smallCopies.discard(copy);
        return false;
      }
      // first the new one: whatever happens, one of the two is in the gallery
      final kept = await _smallCopies.keep(copy);
      if (kept == null) {
        return false;
      }
      var gone = const <String>{};
      try {
        (:gone, hidden: _) = await _remove(same, proven, trash: true);
      } finally {
        if (gone.isEmpty) {
          await _smallCopies.takeBack(kept.id, asset.name);
        } else {
          await _freed.setCopy(gone.first, kept);
        }
      }
      if (gone.length != same.length) {
        return false;
      }
      // the picture of an edit before, when the original came back beside it
      return (await _removeOld(before)).isEmpty;
    } finally {
      if (picture.existsSync()) {
        await picture.delete();
      }
    }
  }

  /// After "Reset": the original comes from Drime and takes its place in the gallery again. false: it could not. null:
  /// nothing of the photo is on this phone, or the original never left.
  Future<bool?> showOriginal(RemoteAsset asset) async {
    final before = (await _smallCopies.look([asset.id])).copies;
    if (before.isEmpty) {
      return null;
    }
    if ((await _localAssetRepository.getIdsByChecksums([?asset.checksum])).isEmpty) {
      final file = await _original(asset.id);
      try {
        final hash = base64Encode((await sha256.bind(file.openRead()).first).bytes);
        // (Drime has no hash of some files, and the app gives them one of its own)
        if (!(asset.checksum?.startsWith('drime:') ?? true) && hash != asset.checksum ||
            await _smallCopies.saveOriginal(
                  file,
                  name: asset.name,
                  taken: asset.createdAt,
                  folder: await _smallCopies.folderOf(before.first.asset.copyId!),
                ) ==
                null) {
          return false;
        }
      } finally {
        if (file.existsSync()) {
          await file.delete();
        }
      }
    }
    // (those from before the app was installed again stay otherwise, and stand beside the original and the next edit)
    final left = await _removeOld(before);
    await _smallCopies.replaced([asset.id]);
    return left.isEmpty;
  }

  /// A new picture in place of the copies of a photo that left this phone before
  Future<bool> _exchange(List<HeldCopy> before, SmallCopy copy) async {
    final kept = await _smallCopies.keep(copy);
    if (kept == null) {
      return false;
    }
    final record = before.first.asset;
    if ((await _removeOld(before)).isNotEmpty) {
      await _smallCopies.takeBack(kept.id, record.name);
      return false;
    }
    await _freed.setCopy(record.id, kept);
    return true;
  }

  /// Takes the pictures of an edit before off the phone. Returns those that are still there, by their ID in the phone's photos.
  Future<Set<String?>> _removeOld(List<HeldCopy> before) async {
    if (before.isEmpty) {
      return const {};
    }
    final own = [
      for (final (:asset, :state) in before)
        if (state != SmallCopyState.foreign) asset,
    ];
    final left = {for (final asset in await _smallCopies.remove(own)) asset.copyId};
    // from before the app was installed again: Android asks
    final foreign = [
      for (final (:asset, :state) in before)
        if (state == SmallCopyState.foreign) asset.copyId!,
    ];
    if (foreign.isNotEmpty) {
      final gone = await _assetMediaRepository.deleteAll(foreign, trash: true);
      await _freed.forgetCopies(gone);
      left.addAll(foreign.toSet().difference(gone.toSet()));
    }
    // (one that was edited in another app is a photo of its own from now on, and does not stand for this one any more)
    left.removeAll([
      for (final (:asset, :state) in before)
        if (state == SmallCopyState.edited) asset.copyId,
    ]);
    return left;
  }

  /// Hide, for photos that left this phone before: their small copies go as well, for good, once Drime was asked that it
  /// still has the original. Returns those of [remoteIds] of which one is still on the phone.
  Future<Set<String>> hideSmallCopies(Iterable<String> remoteIds) async {
    final (:copies, :unclear) = await _smallCopies.look(remoteIds);
    if (copies.isEmpty) {
      return unclear;
    }
    final Set<String> held;
    try {
      held = await _proof.held({for (final (:asset, state: _) in copies) asset.remoteId: asset.checksum});
    } on DrimeException catch (error, stack) {
      _log.warning('Drime could not be asked about the originals of small copies', error, stack);
      return {...unclear, for (final (:asset, state: _) in copies) asset.remoteId};
    }
    final safe = copies.where((copy) => held.contains(copy.asset.remoteId)).toList();
    for (final (:asset, state: _) in safe) {
      try {
        if (await _smallCopies.forHidden(asset.copyId!) case final picture?) {
          await _keepPicture(asset.remoteId, picture);
        }
      } catch (error, stack) {
        // (the photo itself left before: this small copy is nothing to hold on to)
        _log.warning('No picture of a hidden photo could be kept', error, stack);
      }
    }
    final left = [
      for (final copy in copies)
        if (!held.contains(copy.asset.remoteId)) copy.asset,
      ...await _smallCopies.remove([
        for (final (:asset, :state) in safe)
          if (state != SmallCopyState.foreign) asset,
      ]),
    ];
    final foreign = {
      for (final (:asset, :state) in safe)
        if (state == SmallCopyState.foreign) asset.copyId!: asset,
    };
    if (foreign.isNotEmpty) {
      final gone = await _assetMediaRepository.deleteAll(foreign.keys.toList(), trash: false);
      await _freed.forgetCopies(gone);
      left.addAll((foreign..removeWhere((id, _) => gone.contains(id))).values);
    }
    final staying = {...unclear, for (final asset in left) asset.remoteId};
    await _freed.setHidden([
      for (final (:asset, state: _) in copies)
        if (!staying.contains(asset.remoteId)) asset.remoteId,
    ], HiddenForm.smallCopy);
    return staying;
  }

  /// Small copies of these items that this app may only remove after Android asked, by their ID in the phone's photos: from
  /// before it was installed again. They can go with [deleteLocalAssets].
  Future<List<String>> foreignSmallCopies(Iterable<String> remoteIds) async => [
    for (final (:asset, :state) in (await _smallCopies.look(remoteIds)).copies)
      if (state == SmallCopyState.foreign) asset.copyId!,
  ];

  /// Delete: into the phone's trash with them, as their photos go to that of Drime. Returns those of [remoteIds] of which
  /// one is still on the phone.
  Future<Set<String>> trashSmallCopies(Iterable<String> remoteIds) async {
    final (:copies, :unclear) = await _smallCopies.look(remoteIds);
    final left = await _smallCopies.remove([for (final copy in copies) copy.asset], trash: true);
    return {...unclear, for (final asset in left) asset.remoteId};
  }

  Future<void> restoreSmallCopies(Iterable<String> remoteIds) => _smallCopies.restore(remoteIds);

  /// [editedId]: the item in Drime, if the photo was edited in the app; then other apps get to see that
  Future<SmallCopy?> _smallCopy(LocalAsset asset, String? editedId) async {
    try {
      if (editedId != null) {
        final picture = await _edited(editedId);
        try {
          return await _smallCopies.ofEdited(
            picture,
            name: asset.name,
            taken: asset.createdAt,
            folder: await _smallCopies.folderOf(asset.id),
            edge: SmallCopies.edge,
          );
        } finally {
          await picture.delete();
        }
      }
      return await _smallCopies.make(asset);
    } catch (error, stack) {
      _log.warning('No small copy could be made', error, stack);
      return null;
    }
  }

  Future<RemovalCandidatesResult> getRemovalCandidates(
    String userId,
    DateTime cutoffDate, {
    AssetKeepType keepMediaType = AssetKeepType.none,
    bool keepFavorites = true,
    Set<String> keepAlbumIds = const {},
  }) {
    return _localAssetRepository.getRemovalCandidates(
      userId,
      cutoffDate,
      keepMediaType: keepMediaType,
      keepFavorites: keepFavorites,
      keepAlbumIds: keepAlbumIds,
    );
  }

  /// Undo of [deleteLocalAssets]: out of the phone's trash again, with [smallCopies] of [foreignSmallCopies]. false:
  /// Android did not allow it.
  Future<bool> restoreLocalAssets(List<LocalAsset> assets, {List<String> smallCopies = const []}) =>
      _assetMediaRepository.restoreAllFromTrash(assets, pictures: smallCopies);

  Future<int> deleteLocalAssets(List<String> localIds, {bool trash = true}) async {
    if (localIds.isEmpty) {
      return 0;
    }

    int deletedCount = 0;

    for (int index = 0; index < localIds.length; index += _deleteBatchSize) {
      final end = index + _deleteBatchSize < localIds.length ? index + _deleteBatchSize : localIds.length;
      final batch = localIds.sublist(index, end);

      final deletedIds = await _assetMediaRepository.deleteAll(batch, trash: trash);
      if (deletedIds.isEmpty) {
        // somebody said no: not asked again for the next part
        break;
      }
      await _localAssetRepository.deleteAssets(deletedIds);
      deletedCount += deletedIds.length;
    }

    return deletedCount;
  }

  /// Returns album IDs that should be kept by default (e.g., messaging app albums)
  Set<String> getDefaultKeepAlbumIds(List<(String id, String name)> albums) {
    const messagingApps = ['whatsapp', 'telegram', 'signal', 'messenger', 'viber', 'wechat', 'line'];

    final toKeep = <String>{};
    for (final (id, name) in albums) {
      final albumName = name.toLowerCase();
      if (messagingApps.any((app) => albumName.contains(app))) {
        toKeep.add(id);
      }
    }
    return toKeep;
  }
}
