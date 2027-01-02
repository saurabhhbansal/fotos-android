import 'dart:async';

import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/infrastructure/repositories/timeline.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/user.provider.dart';

const _recent = Duration(days: 30);

/// The kinds of photos there are, with their number: in Drime, and on this phone where Drime does not have them yet
final photoKindsProvider = FutureProvider.autoDispose<Map<PhotoKind, int>>((ref) async {
  // read before anything is awaited: afterwards the page may be gone
  final waiting = _onlyHere(ref);
  try {
    final (counts, here) = await (DrimeService.instance.photoKinds(), waiting).wait;
    final kinds = kindsOnPhone(here);
    return {
      for (final kind in PhotoKind.values)
        if ((counts[kind] ?? 0) + (kinds[kind]?.length ?? 0) case final count when count > 0) kind: count,
    };
  } catch (_) {
    // the lists come by themselves once it works, not only with the next visit
    final again = Timer(const Duration(seconds: 10), ref.invalidateSelf);
    ref.onDispose(again.cancel);
    rethrow;
  }
});

final photosOfKindProvider = FutureProvider.autoDispose.family<List<BaseAsset>, PhotoKind>(
  (ref, kind) =>
      findPhotosOfKind(ref.watch(driftProvider), ref.watch(currentUserProvider.select((user) => user?.id)), kind),
);

/// The latest photo of a kind
final kindCoverProvider = FutureProvider.autoDispose.family<BaseAsset?, PhotoKind>((ref, kind) async {
  final photos = await ref.watch(photosOfKindProvider(kind).future);
  return kind.isHistory ? photos.firstOrNull : maxBy(photos, (photo) => photo.createdAt);
});

Future<List<BaseAsset>> findPhotosOfKind(Drift db, String? user, PhotoKind kind) async {
  final (ids, here) = await (
    DrimeService.instance.photosOfKind(kind),
    user == null ? Future.value(const <PhoneFind>[]) : db.timelineRepository.getOnlyOnPhone(user),
  ).wait;
  final photos = await photosByName(db, ids);
  return [
    // (the latest first for those that were looked at or shared)
    for (final id in ids) ?photos[id],
    ...?kindsOnPhone(here)[kind],
  ];
}

Future<List<PhoneFind>> _onlyHere(Ref ref) async {
  final user = ref.watch(currentUserProvider.select((user) => user?.id));
  return user == null ? const [] : ref.watch(driftProvider).timelineRepository.getOnlyOnPhone(user);
}

/// What the phone says of its own photos. What is on the picture is looked at once it is in Drime.
Map<PhotoKind, List<LocalAsset>> kindsOnPhone(List<PhoneFind> photos) {
  final since = DateTime.now().subtract(_recent);
  final found = <PhotoKind, List<LocalAsset>>{};
  for (final (:asset, :folder, :details) in photos) {
    final kinds = {
      ...CategoryRules.ofFile((
        name: asset.name,
        folder: folder,
        isVideo: asset.isVideo,
        isLive: asset.isMotionPhoto,
        width: asset.width,
        height: asset.height,
        make: details?.make,
        model: details?.model,
        lens: details?.lens,
        codec: details?.codec,
        isSpatial: details?.isSpatial ?? false,
        isRead: details?.isRead ?? false,
      )),
      if (asset.isAnimatedImage) PhotoKind.animated,
      if (asset.createdAt.isAfter(since)) PhotoKind.recentlySaved,
    };
    for (final kind in kinds) {
      (found[kind] ??= []).add(asset);
    }
  }
  return found;
}
