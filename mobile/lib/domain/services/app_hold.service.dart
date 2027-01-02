import 'package:collection/collection.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:logging/logging.dart';

/// What goes on after the app was left. The first one counts: a backup rests while originals come back.
enum HoldUser { restore, backup }

/// Keeps the app going while a restore or a backup runs, with one notification for the one that counts (`BackupHold` on
/// the Android side). Both can hold at the same time for a moment, so one that ends does not let go for the other.
class AppHold extends BackupHoldFlutterApi {
  static final _log = Logger('AppHold');

  final BackgroundWorkerFgService _phone;
  final _held = <HoldUser, _Held>{};

  AppHold(this._phone);

  HoldUser? get _front => HoldUser.values.firstWhereOrNull(_held.containsKey);

  /// [isAsked]: somebody started the backup with a tap; [left]: how much it has to send. [title] and [stopLabel] are
  /// the notification's words for a restore. [onStop]: its button was tapped.
  Future<void> begin(
    HoldUser user, {
    required void Function() onStop,
    bool isAsked = false,
    int left = 0,
    String title = '',
    String stopLabel = '',
  }) async {
    _held[user] = _Held(isAsked: isAsked, left: left, title: title, stopLabel: stopLabel, onStop: onStop);
    if (_front == user) {
      await _show(user);
    }
  }

  Future<void> progress(HoldUser user, String text, {required int done, required int total}) async {
    final held = _held[user];
    if (held == null) {
      return;
    }
    held.progress = (text: text, done: done, total: total);
    if (_front == user) {
      await _tell(() => _phone.backupProgress(text, done: done, total: total));
    }
  }

  Future<void> end(HoldUser user) async {
    final wasFront = _front == user;
    if (_held.remove(user) == null) {
      return;
    }
    final next = _front;
    if (next == null) {
      await _tell(_phone.backupEnded);
    } else if (wasFront) {
      await _show(next);
    }
  }

  @override
  void onStop() => _held[_front]?.onStop();

  /// The calls are sent one after the other without waiting in between, so they arrive in this order.
  Future<void> _show(HoldUser user) => _tell(() {
    final held = _held[user]!;
    final progress = held.progress;
    return Future.wait([
      switch (user) {
        HoldUser.restore => _phone.restoreBegan(title: held.title, stopLabel: held.stopLabel),
        HoldUser.backup => _phone.backupBegan(isAsked: held.isAsked, left: held.left),
      },
      if (progress != null) _phone.backupProgress(progress.text, done: progress.done, total: progress.total),
    ]);
  });

  Future<void> _tell(Future<Object?> Function() call) async {
    try {
      await call();
    } catch (error, stack) {
      _log.warning('Android was not told what is going on', error, stack);
    }
  }
}

class _Held {
  final bool isAsked;
  final int left;
  final String title;
  final String stopLabel;
  final void Function() onStop;
  ({String text, int done, int total})? progress;

  _Held({
    required this.isAsked,
    required this.left,
    required this.title,
    required this.stopLabel,
    required this.onStop,
  });
}
