import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/restore_originals.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/small_copies.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

/// null while it is being opened, or nobody is signed in. There is one for every account; it goes on by itself.
final restoreProvider = AsyncNotifierProvider<RestoreNotifier, RestoreOriginals?>(RestoreNotifier.new);

class RestoreNotifier extends AsyncNotifier<RestoreOriginals?> {
  @override
  Future<RestoreOriginals?> build() async {
    final account = ref.watch(currentUserProvider.select((user) => user?.id));
    if (account == null) {
      return null;
    }
    final place = _Phone(
      ref.watch(driftProvider).localAssetRepository,
      ref.watch(storageRepositoryProvider),
      ref.watch(smallCopiesProvider),
      // (asked for anew: what the app knows of it is "denied" until it has asked once)
      () async => (await ref.read(galleryPermissionNotifier.notifier).getGalleryPermissionStatus()).hasAccess,
    );
    final support = await getApplicationSupportDirectory();
    final cache = await getTemporaryDirectory();
    final restore = RestoreOriginals(
      place,
      file: File('${support.path}/restore-$account.json'),
      parts: Directory('${cache.path}/restore'),
    )..changed = () => ref.notifyListeners();
    ref.onDispose(() {
      restore.changed = null;
      unawaited(restore.stop());
    });
    unawaited(restore.kick());
    return restore;
  }

  @override
  bool updateShouldNotify(AsyncValue<RestoreOriginals?> previous, AsyncValue<RestoreOriginals?> next) => true;
}

final restoreOverviewProvider = FutureProvider.autoDispose<RestoreOverview?>(
  (ref) async => (await ref.watch(restoreProvider.future))?.overview(),
);

class _Phone implements RestorePlace {
  final LocalAssetRepository _localAssets;
  final StorageRepository _storage;
  final Future<bool> Function() _mayRead;
  final _phone = SmartApi();
  final SmallCopies _smallCopies;
  final _connectivity = ConnectivityApi();

  _Phone(this._localAssets, this._storage, this._smallCopies, this._mayRead);

  @override
  Future<({String own, Map<String, String> names, int hidden, List<RestoreItem> items})> inDrime() =>
      DrimeService.instance.originals();

  @override
  Future<Set<String>> onPhone() => _localAssets.getChecksums();

  @override
  Future<List<String>> unread(String name) => _localAssets.getUnhashed(name);

  @override
  Future<String?> hash(String localId) async {
    final file = await _storage.getFileForAsset(localId);
    return file == null ? null : base64Encode((await sha256.bind(file.openRead()).first).bytes);
  }

  @override
  Future<void> download(String id, File file) => DrimeService.instance.download(id, file);

  @override
  Future<String?> save(File file, String name, DateTime taken) =>
      _phone.save(file.path, name, taken.millisecondsSinceEpoch, 'Fotos');

  @override
  Future<void> dropSmallCopy(String id) => _smallCopies.replaced([id]);

  @override
  Future<bool> has(String localId) async => await AssetEntity.fromId(localId) != null;

  @override
  Future<int> freeSpace() => _phone.freeSpace();

  @override
  Future<bool> isCharging() async => (await _phone.phoneState()).isCharging;

  @override
  Future<bool> isUnmetered() async => (await _connectivity.getCapabilities()).contains(NetworkCapability.unmetered);

  @override
  Future<bool> isReachable() => DrimeService.instance.isReachable();

  @override
  Future<bool> mayRead() => _mayRead();
}
