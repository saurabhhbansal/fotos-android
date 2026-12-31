import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:logging/logging.dart';

final phoneHeartsProvider = Provider<PhoneHearts>(
  (ref) => PhoneHearts(ref.watch(driftProvider).localAssetRepository, ref.watch(nativeSyncApiProvider)),
);

/// The favorites of the phone's gallery: tells the app's library about them (see `GalleryHearts`), and writes those that
/// were set in the app into the gallery. Android lets apps do that from version 11 on, without asking the person.
class PhoneHearts {
  static final _log = Logger('PhoneHearts');
  static const _part = 500;

  final LocalAssetRepository _localAssets;
  final NativeSyncApi? _native;

  static Future<void> _running = Future.value();

  const PhoneHearts(this._localAssets, [this._native]);

  /// One look after the other, so that each knows what the last one wrote. Never fails: the next one catches up.
  Future<void> look() => _running = _running.then((_) async {
    try {
      final wrong = await _tell();
      // (Android only takes it from an app that is open)
      if (_native != null && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        await _write(wrong, _native);
      }
    } catch (error, stack) {
      _log.warning('The favorites could not be compared', error, stack);
    }
  });

  /// The heart of photos that Drime does not have yet, in the gallery and at once in the app. It goes to Drime with the
  /// backup. Returns those that have it now.
  Future<List<LocalAsset>> set(List<LocalAsset> assets, {required bool isFavorite}) async {
    final done = <LocalAsset>[];
    final native = _native;
    if (native == null) {
      return done;
    }
    for (final part in assets.slices(_part)) {
      if (!await _writePart(native, part, isFavorite)) {
        break;
      }
      await _localAssets.setFavorite([for (final asset in part) asset.id], isFavorite: isFavorite);
      done.addAll(part);
    }
    return done;
  }

  Future<bool> _writePart(NativeSyncApi native, List<LocalAsset> part, bool isFavorite) {
    List<String> idsOf(AssetType type) => [
      for (final asset in part)
        if (asset.type == type) asset.id,
    ];
    return native
        .setFavorites(idsOf(AssetType.image), idsOf(AssetType.video), isFavorite)
        .timeout(const Duration(seconds: 30));
  }

  Future<Map<LocalAsset, bool>> _tell() async {
    final service = DrimeService.instance;
    final (:ids, :checksums) = await service.wantedHearts();
    final assets = await _localAssets.getForHearts(ids: ids, checksums: checksums);
    final wrong = await service.tellHearts([
      for (final asset in assets) (id: asset.id, checksum: asset.checksum!, isFavorite: asset.isFavorite),
    ]);
    return {
      for (final asset in assets)
        if (wrong[asset.id] case final bool isFavorite) asset: isFavorite,
    };
  }

  Future<void> _write(Map<LocalAsset, bool> wrong, NativeSyncApi native) async {
    for (final isFavorite in const [true, false]) {
      final assets = wrong.keys.where((asset) => wrong[asset] == isFavorite);
      for (final part in assets.slices(_part)) {
        if (!await _writePart(native, part, isFavorite)) {
          return;
        }
        await DrimeService.instance.wroteHearts({for (final asset in part) asset.id: isFavorite});
      }
    }
  }

  /// Those of [localIds] that are favorites here while Drime does not know it yet: without the photo on the phone the
  /// heart would be lost.
  Future<Set<String>> notInDrime(List<String> localIds) async {
    final favorites = await _localAssets.getFavorites(localIds);
    if (favorites.isEmpty) {
      return const {};
    }
    try {
      await _tell();
      return await DrimeService.instance.hasUnsent() ? favorites : const {};
    } catch (error, stack) {
      _log.warning('The favorites could not be sent', error, stack);
      return favorites;
    }
  }
}
