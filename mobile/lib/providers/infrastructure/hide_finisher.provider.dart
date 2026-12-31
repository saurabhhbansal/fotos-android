import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/hide_finisher.dart';
import 'package:immich_mobile/drime/phone_files.dart';
import 'package:immich_mobile/infrastructure/repositories/freed_asset.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:path_provider/path_provider.dart';

final phoneFilesProvider = Provider(
  (ref) => PhoneFiles(ref.watch(driftProvider).localAssetRepository, ref.watch(nativeSyncApiProvider)),
);

/// null while it is being opened, when nobody is signed in, and on a phone that only looks at the photos in Drime.
final hideFinisherProvider = AsyncNotifierProvider<HideFinisherNotifier, HideFinisher?>(HideFinisherNotifier.new);

class HideFinisherNotifier extends AsyncNotifier<HideFinisher?> {
  @override
  Future<HideFinisher?> build() async {
    final account = ref.watch(currentUserProvider.select((user) => user?.id));
    if (account == null) {
      return null;
    }
    final place = _Phone(
      ref.watch(phoneFilesProvider),
      ref.watch(driftProvider).freedAssetRepository,
      ref.watch(cleanupServiceProvider),
      ref.watch(assetServiceProvider),
      ref.watch(foregroundUploadServiceProvider),
      ref.watch(connectivityApiProvider),
    );
    final support = await getApplicationSupportDirectory();
    final finisher = HideFinisher(place, file: File('${support.path}/hide-$account.json'))
      ..changed = () => ref.notifyListeners();
    ref.onDispose(() => finisher.changed = null);
    return finisher;
  }

  @override
  bool updateShouldNotify(AsyncValue<HideFinisher?> previous, AsyncValue<HideFinisher?> next) => true;
}

class _Phone implements HidePlace {
  final PhoneFiles _files;
  final FreedAssetRepository _freed;
  final CleanupService _cleanup;
  final AssetService _assets;
  final ForegroundUploadService _upload;
  final ConnectivityApi _connectivity;

  const _Phone(this._files, this._freed, this._cleanup, this._assets, this._upload, this._connectivity);

  @override
  Future<bool> isReachable() => DrimeService.instance.isReachable();

  @override
  Future<Map<String, String?>> files() => _files.hidden();

  @override
  Future<Set<String>> copies() async => (await _freed.getHidden()).toSet();

  @override
  Future<({Set<String> confirmed, Set<String> unpictured})> remove(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
  }) async {
    var confirmed = const <String>{};
    var unpictured = const <String>{};
    await _cleanup.removeStoredInDrime(
      localIds,
      uploaded: uploaded,
      trash: false,
      onProven: (ids) => confirmed = ids,
      onUnpictured: (ids) => unpictured = ids,
    );
    return (confirmed: confirmed, unpictured: unpictured);
  }

  @override
  Future<Map<String, String>> send(Map<String, String?> files, {Set<String>? wait}) async {
    final isUnmetered = wait == null || (await _connectivity.getCapabilities()).contains(NetworkCapability.unmetered);
    final assets = <LocalAsset>[];
    for (final id in files.keys) {
      final asset = await _assets.getLocalAsset(id);
      if (asset == null) {
        continue;
      }
      if (!isUnmetered && ForegroundUploadService.requiresWiFi(asset)) {
        wait.add(id);
      } else {
        assets.add(asset);
      }
    }
    // (hidden there before it arrives, also after signing in again)
    await _assets.markHidden(assets.where((asset) => files[asset.id] == null), isHidden: true);
    final sent = <String, String>{};
    await _upload.uploadManual(
      assets,
      instead: {for (final MapEntry(:key, :value) in files.entries) key: ?value},
      callbacks: UploadCallbacks(onSuccess: (id, remoteId) => sent[id] = remoteId, onError: (id, _) => sent.remove(id)),
    );
    return sent;
  }

  @override
  Future<Set<String>> removeCopies(Set<String> remoteIds) => _cleanup.hideSmallCopies(remoteIds);

  @override
  Future<int> putBack() => _cleanup.returnUnhidden();
}
