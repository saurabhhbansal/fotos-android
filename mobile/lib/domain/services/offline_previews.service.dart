import 'package:collection/collection.dart';
import 'package:logging/logging.dart';

/// Which of these photos have their small picture kept, and how much room all kept ones take. With `keep` they are
/// kept first.
typedef KeptPictures = Future<({Set<String> kept, int bytes})> Function(List<String> ids, {bool keep});

/// How many photos are only in Drime (`total`), how many of them have their small picture on the phone (`stored`), and
/// how much room all kept pictures take
typedef OfflinePreviewState = ({int total, int stored, int bytes});

/// Offline Previews: small pictures of the photos that are only in Drime are loaded ahead and kept, so that the library
/// can be looked through without a connection. As the iPhone app's `OfflineSync`: a few at a time, and only while that
/// costs neither money nor much battery.
class OfflinePreviews {
  static final _log = Logger('OfflinePreviews');

  /// So many between two looks at whether it may go on
  static const _batch = 40;

  /// So much stays free on the phone
  static const minFree = 10 << 30;

  /// The photos that are only in Drime and have no small copy on the phone, the newest first
  final Future<List<String>> Function() _wanted;
  final KeptPictures _kept;

  /// On Wi-Fi, not saving battery, not hot, and with room to spare
  final Future<bool> Function() _mayLoad;
  final bool Function() _isOn;

  Future<void>? _run;

  OfflinePreviews({required this._wanted, required this._kept, required this._mayLoad, required this._isOn});

  Future<OfflinePreviewState> state() async {
    final wanted = await _wanted();
    final (:kept, :bytes) = await _kept(wanted);
    return (total: wanted.length, stored: kept.length, bytes: bytes);
  }

  /// Loads what is missing; [isTimeUp] ends it early. Only one of these runs at a time.
  Future<void> run({bool Function()? isTimeUp}) =>
      _run ??= _load(isTimeUp ?? () => false).whenComplete(() => _run = null);

  Future<void> _load(bool Function() isTimeUp) async {
    if (!_isOn() || !await _mayLoad()) {
      return;
    }
    final wanted = await _wanted();
    final (:kept, bytes: _) = await _kept(wanted);
    var failed = 0;
    for (final batch in wanted.whereNot(kept.contains).slices(_batch)) {
      if (!_isOn() || isTimeUp() || !await _mayLoad()) {
        break;
      }
      final now = (await _kept(batch, keep: true)).kept;
      failed += batch.length - now.length;
      // none of a whole batch: no connection, or no room
      if (now.isEmpty) {
        break;
      }
    }
    if (failed > 0) {
      _log.info('$failed previews could not be loaded this time');
    }
  }
}
