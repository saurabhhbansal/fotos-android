import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/asset_places.model.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';

class AssetPlacesService {
  final RemoteAssetRepository _remote;
  final FreedAssetRepository _freed;
  final StorageRepository _storage;

  const AssetPlacesService(this._remote, this._freed, this._storage);

  /// Where [asset] is. null for a photo of somebody else: it is not part of the person's own Drime.
  Future<AssetPlaces?> of(BaseAsset asset, {required String? userId}) async {
    if (asset is RemoteAsset && asset.ownerId != userId) {
      return null;
    }
    final remoteId = asset.remoteId;
    final remote = remoteId == null ? null : await _remote.get(remoteId);
    // never "safe" for what is not there: an edit on the phone changes the content, which no item in Drime then has
    final drime = switch (remote) {
      null => InDrime.missing,
      RemoteAsset(isTrashed: true) => InDrime.inTrash,
      _ => InDrime.safe,
    };
    // pictures of an edit that stand beside the original are no leftovers
    final copies = [
      for (final record in remoteId == null ? const [] : await _freed.get([remoteId]))
        if (record.copyId != null && record.hidden == null && !record.id.startsWith(FreedAssetRepository.editPrefix))
          record,
    ];

    if (asset.localId case final localId?) {
      final file = await _storage.getFileForAsset(localId);
      final bytes = file == null ? null : await file.length();
      return SmallCopies.isAlone(asset.name)
          ? AssetPlaces(phone: OnPhone.smallCopy, phoneBytes: bytes, drime: drime)
          : AssetPlaces(phone: OnPhone.original, phoneBytes: bytes, drime: drime, hasExtraCopy: copies.isNotEmpty);
    }
    return copies.isEmpty
        ? AssetPlaces(phone: OnPhone.nothing, drime: drime)
        : AssetPlaces(phone: OnPhone.smallCopy, phoneBytes: copies.last.copySize, drime: drime);
  }
}
