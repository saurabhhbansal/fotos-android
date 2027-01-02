import 'dart:async';

import 'package:immich_mobile/drime/drime_api.dart';

/// Drime's trash as it was read at one moment, and the folders that were asked about since. A file whose folder was
/// trashed need not be listed in the trash itself, nor say that it is deleted. So whoever relies on a file in Drime also
/// has to look at every folder above it (`FreeUp.swift` of the iPhone app does the same).
class DrimeTrash {
  /// Deeper than any folder of a library
  static const _deepest = 32;

  final DateTime at;
  final Set<int> ids;
  final Future<DrimeEntry> Function(int id) _ask;

  /// Each is asked about once.
  final Map<int, Future<DrimeEntry>> _folders = {};

  DrimeTrash(this.at, this.ids, {required Future<DrimeEntry> Function(int id) folder}) : _ask = folder;

  /// Neither the [file] nor a folder above it is in the trash. false as well when such a folder is nowhere to be found.
  /// Throws a [DrimeException] when Drime can't be asked about one.
  Future<bool> isOutside(DrimeEntry file) async {
    var current = file;
    for (var depth = 0; depth < _deepest; depth++) {
      if (ids.contains(current.id) || current.deletedAt != null) {
        return false;
      }
      final parent = current.parentId;
      if (parent == null) {
        return true;
      }
      if (ids.contains(parent)) {
        return false;
      }
      try {
        current = await (_folders[parent] ??= _ask(parent));
      } on DrimeException catch (error) {
        if (error.status == 404) {
          return false;
        }
        // (the next file may have more luck)
        unawaited(_folders.remove(parent));
        rethrow;
      }
    }
    return false;
  }
}
