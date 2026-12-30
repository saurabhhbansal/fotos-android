import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

/// The kinds of photos there are, with their number
final photoKindsProvider = FutureProvider.autoDispose<Map<PhotoKind, int>>(
  (ref) => DrimeService.instance.photoKinds(),
);

final photosOfKindProvider = FutureProvider.autoDispose.family<List<RemoteAsset>, PhotoKind>((ref, kind) async {
  final repository = ref.watch(driftProvider).remoteAssetRepository;
  final ids = await DrimeService.instance.photosOfKind(kind);
  return [
    // SQLite takes no more than 32,766 of them at once
    for (var from = 0; from < ids.length; from += 10000) ...await repository.getVisible(ids.skip(from).take(10000).toList()),
  ];
});
