import 'dart:async';

import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/asset_edit.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/tag.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_details.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_exif.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/trashed_local_asset.repository.dart';
import 'package:immich_mobile/repositories/asset_api.repository.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/utils/datetime_helpers.dart';
import 'package:immich_mobile/utils/option.dart';
import 'package:logging/logging.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

class AssetService {
  final RemoteAssetRepository _remoteRepository;
  final RemoteExifRepository _exifRepository;
  final LocalAssetRepository _localRepository;
  final AssetApiRepository _apiRepository;
  final AssetMediaRepository _mediaRepository;
  final TrashedLocalAssetRepository _trashedLocalRepository;
  final PhoneDetails _phoneDetails;

  const AssetService({
    required this._remoteRepository,
    required this._exifRepository,
    required this._localRepository,
    required this._apiRepository,
    required this._mediaRepository,
    required this._trashedLocalRepository,
    required this._phoneDetails,
  });

  Future<BaseAsset?> getAsset(BaseAsset asset) {
    final id = asset is LocalAsset ? asset.id : (asset as RemoteAsset).id;
    return asset is LocalAsset ? _localRepository.get(id) : _remoteRepository.get(id);
  }

  Stream<BaseAsset?> watchAsset(BaseAsset asset) {
    final id = asset is LocalAsset ? asset.id : (asset as RemoteAsset).id;
    return asset is LocalAsset ? _localRepository.watch(id) : _remoteRepository.watch(id);
  }

  Future<List<LocalAsset?>> getLocalAssetsByChecksum(String checksum) {
    return _localRepository.getByChecksum(checksum);
  }

  /// The files of this phone behind [assets], by their content: one photo can be several files.
  Future<List<String>> getPhoneFiles(Iterable<BaseAsset> assets) async => {
    ...assets.map((asset) => asset.localId).nonNulls,
    ...await _localRepository.getIdsByChecksums(assets.map((asset) => asset.checksum).nonNulls),
  }.toList();

  /// These files of the phone, each with its folder
  Future<List<PhoneFile>> getFiles(Iterable<String> localIds) => _localRepository.getFiles(localIds);

  Future<List<RemoteAsset>> getAllRemoteAssetDebugByChecksum(String checksum) {
    return _remoteRepository.getAllDebugForChecksum(checksum);
  }

  Future<RemoteAsset?> getRemoteAsset(String id) {
    return _remoteRepository.get(id);
  }

  Future<List<RemoteAsset>> getStack(RemoteAsset asset) async {
    if (asset.stackId == null) {
      return const [];
    }

    final stack = await _remoteRepository.getStackChildren(asset);
    return [asset, ...stack];
  }

  /// What Drime knows about the photo. What it does not know yet, because the photo is not backed up or was not looked into,
  /// comes from the file on this phone, and a caption that waits to be saved counts already.
  Stream<ExifInfo?> watchExif(BaseAsset asset) {
    final (remoteId, localId) = (asset.remoteId, asset.localId);
    late final fromFile = localId == null ? Future.value(null) : _phoneDetails.read(localId);
    return _latestOf(
      _latestOf(
        remoteId == null ? Stream.value(null) : _remoteRepository.watchExif(remoteId),
        _remoteRepository.watchWaitingPlace(localId),
      ),
      _remoteRepository.watchWaitingCaption([?remoteId, ?localId]),
    ).asyncMap((all) async {
      final ((saved, place), caption) = all;
      final known = place == null
          ? saved
          : (saved ?? const ExifInfo()).copyWith(latitude: place.latitude, longitude: place.longitude);
      final file = known?.width == null ? await fromFile : null;
      if (file == null) {
        return caption == null ? known : (known ?? const ExifInfo()).copyWith(description: caption);
      }
      final hasPlace = known?.hasCoordinates ?? false;
      return (known ?? const ExifInfo()).copyWith(
        description: caption ?? known?.description,
        fileSize: known?.fileSize ?? file.fileSize,
        latitude: hasPlace ? known!.latitude : file.latitude,
        longitude: hasPlace ? known!.longitude : file.longitude,
        city: hasPlace ? known!.city : file.city,
        country: hasPlace ? known!.country : file.country,
        make: known?.make ?? file.make,
        model: known?.model ?? file.model,
        lens: known?.lens ?? file.lens,
        f: known?.f ?? file.f,
        mm: known?.mm ?? file.mm,
        iso: known?.iso ?? file.iso,
        exposureSeconds: known?.exposureSeconds ?? file.exposureSeconds,
      );
    });
  }

  static Stream<(A, B)> _latestOf<A, B>(Stream<A> first, Stream<B> second) {
    (A,)? a;
    (B,)? b;
    final subscriptions = <StreamSubscription>[];
    late final StreamController<(A, B)> controller;
    void tell() {
      if ((a, b) case ((final a,), (final b,))) {
        controller.add((a, b));
      }
    }

    controller = StreamController(
      onListen: () {
        subscriptions
          ..add(
            first.listen((value) {
              a = (value,);
              tell();
            }, onError: controller.addError),
          )
          ..add(
            second.listen((value) {
              b = (value,);
              tell();
            }, onError: controller.addError),
          );
      },
      onCancel: () async {
        await Future.wait([for (final subscription in subscriptions) subscription.cancel()]);
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  /// For a photo that is not in Drime the caption waits for the backup. One that can't be saved now is kept too, and tried
  /// again later: what somebody typed is never lost.
  Future<void> saveCaption(BaseAsset asset, String caption) async {
    final (remoteId, localId) = (asset.remoteId, asset.localId);
    if (remoteId == null) {
      return caption.isEmpty
          ? _remoteRepository.forgetCaption([localId!])
          : _remoteRepository.keepCaption(localId!, caption, checksum: asset.checksum);
    }
    await _remoteRepository.keepCaption(remoteId, caption);
    await _remoteRepository.forgetCaption([?localId]);
    await _sendCaption(assetId: remoteId, remoteId: remoteId, caption: caption);
  }

  Future<void> _sendCaption({required String assetId, required String remoteId, required String caption}) async {
    try {
      await _apiRepository.updateDescription(remoteId, caption);
      await _remoteRepository.updateDescription(remoteId, caption);
      await _remoteRepository.forgetCaption([assetId], caption: caption);
    } catch (error, stack) {
      Logger('AssetService').warning('A caption waits', error, stack);
    }
  }

  /// Captions, dates and places that waited for the backup or for the connection
  Future<void> sendWaiting(String userId) async {
    for (final (:assetId, :remoteId, :caption) in await _remoteRepository.getDueCaptions(userId)) {
      await _sendCaption(assetId: assetId, remoteId: remoteId, caption: caption);
    }
    for (final (:assetId, :remoteId, :dateTime, :location) in await _remoteRepository.getDueChanges(userId)) {
      try {
        await update([remoteId], dateTime: .fromNullable(dateTime), location: .fromNullable(location));
        await _remoteRepository.forgetChange(assetId);
      } catch (error, stack) {
        Logger('AssetService').warning('A date or place waits', error, stack);
      }
    }
  }

  /// A date (ISO 8601 with the time zone) or a place for photos that are not in Drime yet. They show it right away, and
  /// it is sent once they are backed up.
  Future<void> updateHere(Iterable<LocalAsset> assets, {String? dateTime, LatLng? location}) async {
    for (final asset in assets) {
      await _remoteRepository.keepChange(
        asset,
        createdAt: dateTime == null ? null : DateTime.parse(dateTime),
        dateTime: dateTime,
        location: location,
      );
    }
    if (location != null) {
      await readPhone();
    }
  }

  /// Camera and place of the photos that are only on this phone, for the map, places, trips and kinds
  Future<void> readPhone() => _phoneDetails.readAll(_localRepository);

  /// Each keeps its distance to the others.
  Future<void> moveDatesHere(Iterable<LocalAsset> assets, int minutes) async {
    for (final asset in assets) {
      final to = asset.createdAt.toLocal().add(Duration(minutes: minutes));
      await _remoteRepository.keepChange(asset, createdAt: to, dateTime: isoWithOffset(to));
    }
  }

  /// The towns with photos, each with the name of its latest one (`photosByName`)
  Future<List<(String, String)>> getPlaces(String userId) {
    return _remoteRepository.getPlaces(userId);
  }

  Future<(int local, int remote)> getAssetCounts() async {
    return (await _localRepository.getCount(), await _remoteRepository.getCount());
  }

  Future<int> getLocalHashedCount() {
    return _localRepository.getHashedCount();
  }

  Future<List<LocalAlbum>> getSourceAlbums(String localAssetId, {BackupSelection? backupSelection}) {
    return _localRepository.getSourceAlbums(localAssetId, backupSelection: backupSelection);
  }

  Future<void> restoreTrash(List<String> remoteIds) async {
    if (remoteIds.isEmpty) {
      return;
    }

    await _apiRepository.restoreTrash(remoteIds);
    await _remoteRepository.restoreTrash(remoteIds);
  }

  Future<void> stack(String userId, List<String> remoteIds) async {
    if (remoteIds.isEmpty) {
      return;
    }

    final stack = await _apiRepository.stack(remoteIds);
    await _remoteRepository.stack(userId, stack);
  }

  Future<void> unstack(List<String> stackIds) async {
    if (stackIds.isEmpty) {
      return;
    }

    await _remoteRepository.unStack(stackIds);
    await _apiRepository.unStack(stackIds);
  }

  Future<void> update(
    List<String> remoteIds, {
    Option<bool> isFavorite = const .none(),
    Option<AssetVisibility> visibility = const .none(),
    Option<LatLng> location = const .none(),
    Option<String> dateTime = const .none(),
  }) async {
    if (remoteIds.isEmpty) {
      return;
    }

    final parsedDateTime = dateTime.map((dt) => DateTime.parse(dt));
    final offset = RegExp(r'[+-]\d{2}:\d{2}$').firstMatch(dateTime.unwrapOrNull ?? '')?.group(0);

    await _apiRepository.update(
      remoteIds,
      isFavorite: isFavorite,
      visibility: visibility,
      location: location,
      dateTimeOriginal: dateTime,
    );
    await _remoteRepository.updateAssets(
      remoteIds,
      isFavorite: isFavorite,
      visibility: visibility,
      createdAt: parsedDateTime,
    );
    await _exifRepository.updateExif(
      remoteIds,
      location: location,
      dateTimeOriginal: parsedDateTime,
      timeZone: .fromNullable(offset).map((o) => 'UTC$o'),
    );
  }

  /// Each keeps its distance to the others.
  Future<void> moveDates(List<String> remoteIds, int minutes) async {
    if (remoteIds.isEmpty || minutes == 0) {
      return;
    }

    await _apiRepository.update(remoteIds, dateTimeRelative: .some(minutes));
    final distance = Duration(minutes: minutes);
    await _remoteRepository.moveDates(remoteIds, distance);
    await _exifRepository.moveDates(remoteIds, distance);
  }

  /// Hides photos that Drime does not have yet, or shows them again: on this phone at once, and in Drime as soon as they
  /// are there. Only those whose content was read; the rest stays as it is. Returns their IDs on this phone.
  Future<Set<String>> markHidden(Iterable<LocalAsset> assets, {required bool isHidden}) async {
    final checksums = {for (final asset in assets) asset.id: ?asset.checksum};
    if (checksums.isEmpty) {
      return const {};
    }
    await DrimeService.instance.hideContents(checksums.values.toSet(), isHidden: isHidden);
    if (isHidden) {
      await _localRepository.hideHere(checksums.values);
    } else {
      await _localRepository.showHere(checksums.values);
    }
    return checksums.keys.toSet();
  }

  Future<void> trash(List<String> remoteIds) async {
    if (remoteIds.isEmpty) {
      return;
    }

    await _apiRepository.delete(remoteIds, false);
    await _remoteRepository.trash(remoteIds);
    await _localRepository.forgetBackups(remoteIds);
  }

  Future<void> delete(List<String> remoteIds) async {
    if (remoteIds.isEmpty) {
      return;
    }

    await _apiRepository.delete(remoteIds, true);
    await _remoteRepository.deleteAssets(remoteIds);
  }

  Future<void> applyEdits(String remoteId, List<AssetEdit> edits) async {
    if (edits.isEmpty) {
      await _apiRepository.removeEdits(remoteId);
    } else {
      await _apiRepository.editAsset(remoteId, edits);
    }
  }

  Future<int> deleteLocal(List<String> localIds, {bool trash = true}) async {
    if (localIds.isEmpty) {
      return 0;
    }

    final deletedIds = await _mediaRepository.deleteAll(localIds, trash: trash);
    if (deletedIds.isEmpty) {
      return 0;
    }

    if (trash && CurrentPlatform.isAndroid && Store.get(StoreKey.manageLocalMediaAndroid, false)) {
      await _trashedLocalRepository.applyTrashedAssets(deletedIds);
    } else {
      await _localRepository.deleteAssets(deletedIds);
    }
    return deletedIds.length;
  }

  Future<LocalAsset?> getLocalAsset(String id) {
    return _localRepository.get(id);
  }

  Future<List<Tag>> getTags(String assetId) {
    return _apiRepository.getAssetTags(assetId);
  }

  /// What Drime has of a photo that was edited on this phone since, and whether another photo is still the same as that
  Future<({String id, bool isUsed})?> getPreviousVersion(String localId) async {
    final id = await _localRepository.getPreviousRemoteId(localId);
    return id == null ? null : (id: id, isUsed: await _localRepository.isPreviousUsed(localId));
  }

  /// [isStacked]: it took the place of the version before already
  Future<void> stackEditedUpload(String localId, String remoteId, String? checksum, {bool isStacked = false}) async {
    // a manual upload of an asset that was never hashed has no checksum yet, so we need to fetch it from the server
    final uploadedChecksum = checksum ?? await _apiRepository.getChecksum(remoteId);
    try {
      // previous_checksum still points at the version the server had before this upload
      final previousId = await _localRepository.getPreviousRemoteId(localId);
      if (!isStacked && previousId != null && previousId != remoteId) {
        await _apiRepository.stack([remoteId, previousId]);
      }
    } finally {
      // the upload went through even when the stack call did not, so this version is the new base
      await _localRepository.updatePreviousChecksum(localId, uploadedChecksum);
    }
  }
}
