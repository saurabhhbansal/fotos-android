import 'dart:convert';

import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/shared_notes.dart';

/// What the iPhone app notes about an iCloud Shared Album whose photos it copied to Drime (`AlbumSyncRules.swift`). Only
/// read here.
class SyncedAlbum {
  static const folderName = 'Synced Albums';
  static const _file = 'fotos-album-sync';
  static const _version = 1;
  static const maxBytes = 8 << 20;

  final String title;
  final List<Map<String, dynamic>> _items;

  const SyncedAlbum._(this.title, this._items);

  /// (with a second file of the same name Drime adds a number)
  static bool isFile(DrimeEntry entry) {
    final name = entry.name.toLowerCase();
    return !entry.isFolder && name.startsWith(_file) && name.endsWith('.json') && entry.size <= maxBytes;
  }

  /// Null: not readable, or from a newer version that may mean something else
  static SyncedAlbum? read(List<int> bytes) {
    try {
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      return bytes.length > maxBytes || (json['version'] as int? ?? 1) > _version
          ? null
          : SyncedAlbum._(json['title'] as String, (json['items'] as List).cast<Map<String, dynamic>>());
    } on Exception {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// The photos of it that are still in its folder, oldest first
  List<SharedPhoto> photos(List<DrimeEntry> files) {
    final there = {
      for (final file in files)
        if (!file.isFolder) file.id: file,
    };
    final photos = <SharedPhoto>[];
    for (final item in _items) {
      final (entry, taken) = (there[item['entry']], item['taken']);
      if (entry == null || taken is! num || item['chosen'] != true) {
        continue;
      }
      photos.add(
        SharedPhoto(
          entry: entry,
          taken: DateTime.fromMillisecondsSinceEpoch((taken * 1000).round(), isUtc: true),
          offset: switch (item['offset']) {
            final int seconds => Duration(seconds: seconds),
            _ => null,
          },
          duration: switch (item['durationMs']) {
            final int length => Duration(milliseconds: length),
            _ => null,
          },
          motion: there[item['liveEntry']],
        ),
      );
    }
    return photos..sort((a, b) => a.taken.compareTo(b.taken));
  }
}
