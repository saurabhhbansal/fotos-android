import 'dart:convert';

import 'package:collection/collection.dart';

/// "Camera uploads/fotos-library.json": which clouds a library is on (docs/devices-format.md of the iPhone app, section 8).
/// A library without the file is on Drime only. This version writes nothing of it: it only keeps every original while the
/// library is on a cloud it can't check, which a newer version on another device can have added.
abstract final class SharedLibrary {
  static const file = 'fotos-library.json';
  static const version = 1;
  static const _largest = 1 << 20;

  /// Also " (1)", which Drime may add to a name that is taken
  static bool isFile(String name) {
    final lower = name.toLowerCase();
    return lower == file || (lower.startsWith('fotos-library (') && lower.endsWith(').json'));
  }

  /// null: not such a file
  static Map<String, dynamic>? read(List<int> bytes) {
    if (bytes.length >= _largest) {
      return null;
    }
    try {
      final json = jsonDecode(utf8.decode(bytes));
      return json is Map<String, dynamic> && json['version'] is int && json['clouds'] is List ? json : null;
    } on FormatException {
      return null;
    }
  }

  /// Must [device] keep every original? [copies]: every copy of the file, null for one that could not be understood. Yes
  /// if a copy or an entry says something this version can't understand, if the version is newer, or if a cloud other than
  /// Drime is still there and this device has to do with it (a drive belongs to one device). Of two entries of one cloud
  /// the later counts, so that a removal is not undone by an older copy.
  static bool holdsOriginals(Iterable<Map<String, dynamic>?> copies, {required String device}) {
    final clouds = <String, Map<String, dynamic>>{};
    for (final copy in copies) {
      if (copy == null || (copy['version'] as int) > version) {
        return true;
      }
      for (final entry in copy['clouds'] as List) {
        if (entry case {'cloudId': final String id, 'kind': final String kind} when id.isNotEmpty && kind.isNotEmpty) {
          final known = clouds[id];
          if (known == null || _changedAt(entry) > _changedAt(known)) {
            clouds[id] = entry as Map<String, dynamic>;
          }
        } else {
          return true;
        }
      }
    }
    return clouds.values.whereNot((cloud) => cloud['removedAt'] is num).any((cloud) {
      final owner = cloud['device'];
      return (owner is! String || owner == device) && cloud['kind'] != 'drime';
    });
  }

  static num _changedAt(Map<dynamic, dynamic> cloud) => switch (cloud['changedAt']) {
    final num at => at,
    _ => 0,
  };
}
