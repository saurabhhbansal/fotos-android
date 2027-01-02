import 'dart:async';

/// Which items that are only in Drime have a small copy on this phone, so that they can be drawn from it, also without a
/// connection. Asked while pictures are built, so the answer is at hand.
class SmallCopyIndex {
  SmallCopyIndex._();

  static final instance = SmallCopyIndex._();

  /// item in Drime → the ID of its small copy in the phone's photos
  Map<String, String> _copies = const {};
  StreamSubscription<Map<String, String>>? _watching;

  String? of(String remoteId) => _copies[remoteId];

  /// Keeps up with [copies]. Done once the first ones are there.
  Future<void> watch(Stream<Map<String, String>> copies) async {
    await _watching?.cancel();
    final first = Completer<void>();
    _watching = copies.listen((now) {
      _copies = now;
      if (!first.isCompleted) {
        first.complete();
      }
    });
    await first.future;
  }
}
