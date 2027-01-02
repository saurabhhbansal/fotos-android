import 'dart:io';

import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/optimize_notice.service.dart';
import 'package:immich_mobile/domain/services/optimize_storage.service.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/restore_originals.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/optimize.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:path_provider/path_provider.dart';

final optimizeStorageProvider = Provider<OptimizeStorage>((ref) {
  final cleanup = ref.watch(cleanupServiceProvider);
  // (works in the background too, where nothing of the screens is there)
  String? account() => Store.tryGet(StoreKey.currentUser)?.id;
  return OptimizeStorage(
    store: OptimizeRepository(() async => File('${(await getApplicationSupportDirectory()).path}/optimize.json')),
    proof: DrimeProof(ref.watch(driftProvider).localAssetRepository, ref.watch(storageRepositoryProvider)),
    cleanup: cleanup,
    notice: const OptimizeNotice(),
    config: () => ref.read(settingsProvider).appConfig.cleanup,
    candidates: () async {
      final user = account();
      if (user == null) {
        return const [];
      }
      final config = ref.read(settingsProvider).appConfig.cleanup;
      final result = await cleanup.getRemovalCandidates(
        user,
        DateTime.now().subtract(Duration(days: config.cutoffDaysAgo)),
        keepMediaType: config.keepMediaType,
        keepFavorites: config.keepFavorites,
        keepAlbumIds: config.keepAlbumIds.toSet(),
      );
      return result.assets.sortedBy((asset) => asset.createdAt).map((asset) => asset.id).toList();
    },
    // (asking the restore itself would go on with it)
    isRestoring: () async => switch (account()) {
      final user? => RestoreOriginals.isActiveIn(await restoreFile(user)),
      null => false,
    },
    isReachable: () async => DrimeService.isRunning && await DrimeService.instance.isReachable(),
  );
});

/// What is ready to be removed, however little: the row under the switch
final optimizeReadyProvider = FutureProvider.autoDispose<OptimizeReady>(
  (ref) => ref.watch(optimizeStorageProvider).ready(),
);

/// What the card in the library offers; null while there is nothing to offer, or the person wants to be told by a
/// notification only
final optimizeOfferProvider = FutureProvider.autoDispose<OptimizeReady?>((ref) async {
  final (reminder, _, _) = ref.watch(
    appConfigProvider.select(
      (config) => (config.cleanup.optimizeReminder, config.cleanup.optimize, config.cleanup.optimizeMinimumMb),
    ),
  );
  return reminder == OptimizeReminder.notification ? null : ref.watch(optimizeStorageProvider).offer();
});
