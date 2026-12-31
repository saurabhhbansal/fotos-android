import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_copies.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';

/// One of several exact copies. `asset` is null for one that the app's own listing does not have yet.
typedef DuplicateCopy = ({String id, String folder, BaseAsset? asset});

final phoneCopiesProvider = Provider(
  (ref) => PhoneCopies(
    ref.watch(driftProvider).localAssetRepository,
    ref.watch(storageRepositoryProvider),
    ref.watch(assetServiceProvider),
    ref.watch(phoneFilesProvider),
    ref.watch(nativeSyncApiProvider),
  ),
);

/// Newest first, in each group the one to keep first
final phoneDuplicatesProvider = FutureProvider.autoDispose<List<List<DuplicateCopy>>>((ref) async {
  final groups = await ref.watch(phoneCopiesProvider).find();
  return [
    for (final group in groups)
      [for (final copy in group) (id: copy.asset.id, folder: copy.folders.join(', '), asset: copy.asset)],
  ];
});

final drimeDuplicatesProvider = FutureProvider.autoDispose<List<List<DuplicateCopy>>>((ref) async {
  final assets = ref.watch(driftProvider).remoteAssetRepository;
  final groups = await DrimeService.instance.duplicates();
  return [
    for (final group in groups)
      [for (final copy in group) (id: copy.id, folder: copy.folder, asset: await assets.get(copy.id))],
  ];
});
