import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:stream_transform/stream_transform.dart';

/// (a sync writes many times in a row)
const _quiet = Duration(seconds: 3);

/// Works the provider out again shortly after the library changed, and on a new day. Hand the returned function the photos
/// that the provider shows: once one of them is hidden, archived or deleted, it doesn't wait.
///
/// Call it before anything is awaited, so that no change is missed.
void Function(Iterable<String> assetIds) followLibrary(Ref ref) {
  final repository = ref.watch(driftProvider).remoteAssetRepository;
  final now = DateTime.now();
  final midnight = Timer(
    DateTime(now.year, now.month, now.day + 1).difference(now) + const Duration(seconds: 5),
    ref.invalidateSelf,
  );
  final changes = repository.watchLibrary().debounce(_quiet).listen((_) => ref.invalidateSelf());
  StreamSubscription<void>? shown;
  var isOver = false;
  ref.onDispose(() {
    isOver = true;
    midnight.cancel();
    unawaited(changes.cancel());
    unawaited(shown?.cancel());
  });

  return (assetIds) {
    final ids = assetIds.toSet();
    if (isOver || ids.isEmpty) {
      return;
    }
    unawaited(shown?.cancel());
    shown = repository.watchVisible(ids).where((visible) => visible.length < ids.length).take(1).listen((_) {
      ref.invalidateSelf();
    });
  };
}
