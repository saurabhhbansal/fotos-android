import 'package:collection/collection.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/config/cleanup_config.dart';
import 'package:immich_mobile/domain/models/optimize.model.dart';
import 'package:immich_mobile/domain/services/optimize_notice.service.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/infrastructure/repositories/optimize.repository.dart';
import 'package:immich_mobile/services/cleanup.service.dart';

/// What is ready to be removed: how many photos, and how much room they take
typedef OptimizeReady = ({int count, int bytes});

/// "Optimize storage", as the iPhone app's `OptimizeStorage` does it. The slow part of Free Up Space runs ahead of time:
/// Drime proves that it holds each original, and the proof is kept. Once enough is ready the app offers it. Nothing
/// leaves the phone without a tap, and Drime is asked again right before.
class OptimizeStorage {
  /// So many are checked while the app is in front, and so many at night on the charger.
  static const inFront = 100;
  static const atNight = 3000;

  /// So many between two looks at whether it may go on
  static const _part = 20;

  /// So many of those on the list are asked about at once
  static const _asked = 500;

  final OptimizeRepository _store;
  final DrimeProof _proof;
  final CleanupService _cleanup;
  final OptimizeNotice _notice;

  final CleanupConfig Function() _config;

  /// The photos that Free Up Space would take now, the oldest first
  final Future<List<String>> Function() _candidates;
  final Future<bool> Function() _isRestoring;
  final Future<bool> Function() _isReachable;
  final DateTime Function() _now;

  Future<void>? _run;

  OptimizeStorage({
    required this._store,
    required this._proof,
    required this._cleanup,
    required this._notice,
    required this._config,
    required this._candidates,
    required this._isRestoring,
    required this._isReachable,
    this._now = DateTime.now,
  });

  bool get _isOn => _config().optimize;

  /// Checks up to [limit] photos that are not on the list yet; [isTimeUp] ends it early. With [announce] (the app is
  /// not in front) a notification says when there is enough. Only one of these runs at a time.
  Future<void> prepare({required int limit, bool Function()? isTimeUp, bool announce = false}) =>
      _run ??= _prepare(limit, isTimeUp ?? () => false, announce).whenComplete(() => _run = null);

  Future<void> _prepare(int limit, bool Function() isTimeUp, bool announce) async {
    if (!_isOn || await _isRestoring()) {
      return;
    }
    final candidates = await _candidates();
    final before = await _store.read();
    // what no longer qualifies goes: deleted, edited, hidden, made a favorite, younger than the chosen age
    final same = await _stillHeld(await _stillReady(before.ready, candidates));
    final dropped = before.ready.keys.toSet().difference(same.keys.toSet());
    await _store.update((state) => state.copyWith(ready: _without(state.ready, dropped)));

    final open = candidates.whereNot(same.containsKey);
    final turn = [...open.whereNot(before.failed.contains), ...open.where(before.failed.contains)].take(limit);
    for (final part in turn.slices(_part)) {
      if (!_isOn || isTimeUp() || await _isRestoring()) {
        break;
      }
      final Map<String, ProvenFile> proven;
      try {
        proven = await _proof.proven(part);
      } on DrimeException catch (error) {
        if (error.status != DrimeException.unknownCloud) {
          rethrow;
        }
        // none can leave: the removal itself says why
        break;
      }
      // nothing of a part, and Drime does not answer: that is not for the photos to answer for
      if (proven.isEmpty && !await _isReachable()) {
        break;
      }
      // (it can have been turned off while they were compared)
      if (!_isOn) {
        break;
      }
      await _store.update(
        (state) => state.copyWith(
          ready: {...state.ready, ...proven},
          failed: state.failed.union(part.whereNot(proven.containsKey).toSet()).difference(proven.keys.toSet()),
        ),
      );
    }
    if (announce) {
      await _announce();
    }
  }

  /// Those of [files] that are still among [candidates] and were not changed since they were compared.
  Future<Map<String, ProvenFile>> _stillReady(Map<String, ProvenFile> files, List<String> candidates) async {
    final qualifying = candidates.toSet();
    final same = await _proof.unchanged(files.keys.where(qualifying.contains), files);
    return {for (final id in same) id: files[id]!};
  }

  /// Those of [files] that Drime still holds as they were compared; one that it does not is compared again. While it
  /// can't be asked, all stay: nothing leaves without asking it once more.
  Future<Map<String, ProvenFile>> _stillHeld(Map<String, ProvenFile> files) async {
    final held = <String, ProvenFile>{};
    for (final part in files.keys.slices(_asked)) {
      try {
        for (final id in await _proof.stillTrue(part, files)) {
          held[id] = files[id]!;
        }
      } on DrimeException {
        return files;
      }
    }
    return held;
  }

  static Map<String, ProvenFile> _without(Map<String, ProvenFile> files, Set<String> ids) => {
    for (final MapEntry(:key, :value) in files.entries)
      if (!ids.contains(key)) key: value,
  };

  /// Once for a list: not again until it grew by half or the snooze ended.
  Future<void> _announce() async {
    final state = await _store.read();
    if (_config().optimizeReminder == OptimizeReminder.inApp ||
        !_isDue(state) ||
        state.bytes <= state.notifiedBytes * 3 ~/ 2 ||
        await _isRestoring()) {
      return;
    }
    await _notice.show((count: state.ready.length, bytes: state.bytes));
    await _store.update((now) => now.copyWith(notifiedBytes: state.bytes));
  }

  bool _isDue(OptimizeState state) =>
      _isOn &&
      state.ready.isNotEmpty &&
      state.bytes >= _config().optimizeMinimumMb * 1000 * 1000 &&
      !(state.snoozedUntil?.isAfter(_now()) ?? false);

  /// All that is ready, however little
  Future<OptimizeReady> ready() async {
    final state = await _store.read();
    return (count: state.ready.length, bytes: state.bytes);
  }

  /// What the card offers; null while there is nothing to offer
  Future<OptimizeReady?> offer() async {
    final state = await _store.read();
    if (!_isDue(state) || await _isRestoring()) {
      return null;
    }
    return (count: state.ready.length, bytes: state.bytes);
  }

  /// What the review shows, and exactly what its button removes: the list goes on changing in the background meanwhile.
  Future<Map<String, ProvenFile>> batch() async => _stillReady((await _store.read()).ready, await _candidates());

  /// Removes what was reviewed, as far as it still qualifies: nothing is added to it.
  Future<({int deleted, int kept, int bytes})> freeUp(Map<String, ProvenFile> batch) async {
    final qualifying = (await _candidates()).toSet();
    final still = {
      for (final MapEntry(:key, :value) in batch.entries)
        if (qualifying.contains(key)) key: value,
    };
    var bytes = 0;
    final (:deleted, kept: _) = await _cleanup.removeProven(
      still,
      smallCopies: _config().smallCopies,
      onFreed: (size) => bytes += size,
    );
    if (deleted > 0) {
      // what was not reviewed, and what did not go, stays ready
      final left = (await _candidates()).toSet();
      final gone = batch.keys.toSet().difference(left);
      await _store.update((state) => state.copyWith(ready: _without(state.ready, gone), notifiedBytes: 0));
      await _notice.clear();
    }
    return (deleted: deleted, kept: batch.length - deleted, bytes: bytes);
  }

  /// Not to be asked again for [time]
  Future<void> later(Duration time) async {
    final until = _now().add(time);
    await _store.update((state) => state.copyWith(snoozedUntil: () => until, notifiedBytes: 0));
    await _notice.clear();
  }

  /// Forgets the list, as turning it off does.
  Future<void> clear() async {
    await _store.update((_) => const OptimizeState());
    await _notice.clear();
  }
}
