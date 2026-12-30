import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';

final featuredProvider = FutureProvider.autoDispose<List<RemoteAsset>>((ref) async {
  final repository = ref.watch(driftProvider).remoteAssetRepository;
  final follow = followLibrary(ref);
  final photos = await repository.getVisible(await DrimeService.instance.featured());
  follow(photos.map((photo) => photo.id));
  return photos;
});
