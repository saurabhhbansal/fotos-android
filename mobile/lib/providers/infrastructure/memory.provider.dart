import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/user.provider.dart';

/// Those somebody made, a birthday that is near, this day in earlier years, then the others by date
final memoriesProvider = FutureProvider.autoDispose<List<Memory>>((ref) async {
  final (userId, isOn) = ref.watch(currentUserProvider.select((user) => (user?.id, user?.memoryEnabled ?? true)));
  if (userId == null || !isOn) {
    return const [];
  }
  final db = ref.watch(driftProvider);
  final follow = followLibrary(ref);
  try {
    final found = await DrimeService.instance.memories();
    final photos = await photosByName(db, [for (final memory in found) ...memory.photos]);
    final leftOut = await db.remoteAssetRepository.getLeftOut();
    final memories = [
      for (final memory in found)
        if ([
              for (final name in memory.photos)
                if (photos[name] case final photo? when memory.kind == MemoryKind.custom || !leftOut.contains(name))
                  photo,
            ]
            case final List<BaseAsset> assets when assets.length >= MemoryRules.least)
          Memory(
            id: memory.id,
            kind: memory.kind,
            date: memory.date,
            year: memory.year,
            name: memory.name,
            personId: memory.person,
            title: memory.title,
            isFavorite: memory.isFavorite,
            assets: assets,
            cover: assets.contains(photos[memory.cover]) ? photos[memory.cover]! : assets[assets.length ~/ 3],
          ),
    ];
    follow([
      for (final memory in memories)
        for (final asset in memory.assets) photoName(asset),
    ]);
    return memories;
  } catch (_) {
    // they come by themselves once it works, not only with the next visit
    final again = Timer(const Duration(seconds: 10), ref.invalidateSelf);
    ref.onDispose(again.cancel);
    rethrow;
  }
});

/// The people who don't come up in memories and Featured Photos
final quietPeopleProvider = FutureProvider.autoDispose<Set<String>>((_) => DrimeService.instance.quietPeople());
