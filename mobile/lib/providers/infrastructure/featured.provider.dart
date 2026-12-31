import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';

final featuredProvider = FutureProvider.autoDispose<List<BaseAsset>>((ref) async {
  final db = ref.watch(driftProvider);
  final follow = followLibrary(ref);
  final found = await photosByName(db, await DrimeService.instance.featured());
  final leftOut = await db.remoteAssetRepository.getLeftOut();
  final photos = found.values.where((photo) => !leftOut.contains(photo.id)).toList()
    ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  follow(photos.map(photoName));
  return photos;
});
