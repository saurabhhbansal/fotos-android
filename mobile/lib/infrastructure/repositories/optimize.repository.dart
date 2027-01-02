import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/domain/models/optimize.model.dart';
import 'package:logging/logging.dart';

/// The [OptimizeState] in a file. The app in front and its work in the background both use it, so it is read anew each
/// time and replaced as a whole.
class OptimizeRepository {
  static final _log = Logger('OptimizeRepository');

  final Future<File> Function() _file;

  Future<void> _writing = Future.value();

  OptimizeRepository(this._file);

  Future<OptimizeState> read() async {
    final file = await _file();
    try {
      if (file.existsSync()) {
        return OptimizeState.fromJson(jsonDecode(await file.readAsString()) as Map<String, dynamic>);
      }
    } catch (error, stack) {
      // (it only saves time: the photos are compared again)
      _log.warning('The list of checked photos could not be read', error, stack);
    }
    return const OptimizeState();
  }

  /// Changes what is there now; one change at a time.
  Future<void> update(OptimizeState Function(OptimizeState state) change) {
    Future<void> write(_) async {
      final next = change(await read());
      final file = await _file();
      final part = File('${file.path}.part');
      await part.writeAsString(jsonEncode(next.toJson()), flush: true);
      await part.rename(file.path);
    }

    return _writing = _writing.then(write, onError: write);
  }
}
