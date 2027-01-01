import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/offline_previews.service.dart';
import 'package:immich_mobile/domain/services/small_copy_index.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';

final offlinePreviewsProvider = Provider<OfflinePreviews>((ref) {
  final assets = ref.watch(driftProvider).remoteAssetRepository;
  return OfflinePreviews(
    wanted: () async {
      final owner = ref.read(currentUserProvider)?.id;
      if (owner == null) {
        return const [];
      }
      // (those with a small copy on the phone are drawn from it)
      return (await assets.getDrimeOnlyIds(owner)).where((id) => SmallCopyIndex.instance.of(id) == null).toList();
    },
    kept: (ids, {keep = false}) => DrimeService.instance.offlinePictures(ids, keep: keep),
    mayLoad: () async {
      if (!DrimeService.isRunning || (ref.exists(restoreProvider) && ref.read(isRestoreBusyProvider))) {
        return false;
      }
      final network = await ref.read(connectivityApiProvider).getCapabilities();
      if (!network.contains(NetworkCapability.unmetered)) {
        return false;
      }
      final phone = SmartApi();
      final state = await phone.phoneState();
      return !state.isSaving && !state.isHot && await phone.freeSpace() > OfflinePreviews.minFree;
    },
    isOn: () => ref.read(settingsProvider).appConfig.cleanup.offlinePreviews,
  );
});

/// What the setting says about the previews that are kept
final offlinePreviewStateProvider = FutureProvider.autoDispose<OfflinePreviewState>(
  (ref) => ref.watch(offlinePreviewsProvider).state(),
);
