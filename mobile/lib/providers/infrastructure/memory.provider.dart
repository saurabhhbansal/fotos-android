import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/domain/services/memory.service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/library_changes.dart';
import 'package:immich_mobile/providers/user.provider.dart';

final memoryLaneProvider = FutureProvider.autoDispose<List<Memory>>(
  (ref) => _memories(ref, (service, userId) => service.getMemoryLane(userId)),
);

final allMemoriesProvider = FutureProvider.autoDispose.family<List<Memory>, bool>(
  (ref, onlyFavorites) => _memories(ref, (service, userId) => service.getAll(userId, onlyFavorites: onlyFavorites)),
);

Future<List<Memory>> _memories(
  Ref ref,
  Future<List<Memory>> Function(MemoryService service, String userId) load,
) async {
  final (userId, enabled) = ref.watch(currentUserProvider.select((user) => (user?.id, user?.memoryEnabled ?? true)));
  if (userId == null || !enabled) {
    return const [];
  }

  final repository = ref.watch(driftProvider).memoryRepository;
  final subscription = repository.watchChanges().listen((_) => ref.invalidateSelf());
  ref.onDispose(subscription.cancel);

  final follow = followLibrary(ref);
  final memories = await load(MemoryService(repository), userId);
  follow([
    for (final memory in memories)
      for (final asset in memory.assets) asset.id,
  ]);
  return memories;
}
