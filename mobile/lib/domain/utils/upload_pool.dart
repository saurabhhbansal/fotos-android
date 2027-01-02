import 'dart:collection';

/// Does [run] for each of [items] in their order, [atATime] at once but never more than one that [isHeavy]: the others go
/// ahead of one that waits. (The iPhone app sends two at a time, and one video at most.) Once [shouldStop], no further one
/// is begun.
Future<void> runInPool<T>(
  List<T> items, {
  required Future<void> Function(T item) run,
  required bool Function(T item) isHeavy,
  required int atATime,
  bool Function()? shouldStop,
}) async {
  final held = Queue<T>();
  var next = 0;
  var isHeavyUnderWay = false;

  /// null: nothing may begin now
  (T,)? take() {
    if (!isHeavyUnderWay && held.isNotEmpty) {
      return (held.removeFirst(),);
    }
    while (next < items.length) {
      final item = items[next++];
      if (!isHeavyUnderWay || !isHeavy(item)) {
        return (item,);
      }
      held.add(item);
    }
    return null;
  }

  Future<void> worker() async {
    while (!(shouldStop?.call() ?? false)) {
      // (one that finds nothing ends: whoever works on the heavy one goes on with those that wait)
      final taken = take();
      if (taken == null) {
        break;
      }
      final (item,) = taken;
      final isThisHeavy = isHeavy(item);
      isHeavyUnderWay |= isThisHeavy;
      try {
        await run(item);
      } finally {
        if (isThisHeavy) {
          isHeavyUnderWay = false;
        }
      }
    }
  }

  await Future.wait([for (var i = 0; i < atATime; i++) worker()]);
}
