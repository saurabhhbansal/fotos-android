import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';

/// A photo on this phone, and whether it is a favorite in the phone's gallery
typedef GalleryHeart = ({String id, String checksum, bool isFavorite});

/// The gallery's heart as it was last seen; `wrote`: what the app has written there since, until the phone's own listing
/// shows it
typedef _Seen = ({String checksum, bool isFavorite, bool? wrote});

/// Brings the hearts of the phone's gallery and those of the app together. The gallery doesn't say when a heart was set,
/// so the app remembers how each one was: one that differs from that was changed there in the meantime, which is the later
/// change. That there is no heart in the gallery alone never takes one away.
class GalleryHearts {
  final DrimeLibrary library;
  final File _file;
  final Map<String, _Seen> _seen = {};
  Future<void> _saving = Future.value();

  GalleryHearts(this.library, Directory directory) : _file = File('${directory.path}/gallery-hearts.json');

  Future<void> load() async {
    _seen.clear();
    try {
      final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      for (final MapEntry(:key, value: [checksum as String, isFavorite as bool, wrote as bool?]) in json.entries) {
        _seen[key] = (checksum: checksum, isFavorite: isFavorite, wrote: wrote);
      }
    } on FileSystemException {
      // nothing seen yet
    } catch (_) {
      // damaged: looked at as if for the first time, which takes no heart away
      _seen.clear();
    }
  }

  Future<void> _save() => _saving = _saving.catchError((_) {}).then((_) async {
    final partial = File('${_file.path}.new');
    await partial.writeAsString(
      jsonEncode({
        for (final MapEntry(:key, :value) in _seen.entries) key: [value.checksum, value.isFavorite, value.wrote],
      }),
      flush: true,
    );
    await partial.rename(_file.path);
  });

  Future<void> clear() async {
    _seen.clear();
    await _save();
  }

  Object? _word(DrimeEntry entry) => library.notes.photo(entry, 'favorite');

  /// Which photos the app has to tell about besides the gallery's favorites
  ({List<String> ids, List<String> checksums}) get wanted => (
    ids: _seen.keys.toList(),
    checksums: [
      for (final item in library.items)
        if (_word(item.entry) != null) item.checksum,
    ],
  );

  /// Takes over what the gallery says. Returns the photos whose heart in the gallery has to become another one.
  /// [uploaded]: the photo was just sent as this file.
  Future<Map<String, bool>> look(List<GalleryHeart> hearts, {DrimeEntry? uploaded}) async {
    if (library.isReadOnly || hearts.isEmpty) {
      return const {};
    }
    final entries = {
      if (uploaded == null)
        for (final item in library.items)
          if (!item.isTrashed) item.checksum: item.entry,
    };
    final known = [
      for (final heart in hearts)
        if (uploaded ?? entries[heart.checksum] case final entry?) (heart, entry),
    ];
    // the same photo can be on the phone more than once
    final favorites = {
      for (final (heart, _) in known)
        if (heart.isFavorite) heart.checksum,
    };
    final changes = <int, (DrimeEntry, bool)>{};
    var hasNews = false;
    void see(GalleryHeart heart) {
      _seen[heart.id] = (checksum: heart.checksum, isFavorite: heart.isFavorite, wrote: null);
      hasNews = true;
    }

    for (final (heart, entry) in known) {
      final word = changes[entry.id]?.$2 ?? _word(entry);
      final before = _seen[heart.id];
      if (before == null || before.checksum != heart.checksum) {
        if (heart.isFavorite && word == null) {
          changes[entry.id] = (entry, true);
        }
        if (heart.isFavorite || word != null) {
          see(heart);
        }
      } else if (before.wrote == heart.isFavorite) {
        see(heart);
      } else if (before.isFavorite != heart.isFavorite) {
        final isFavorite = favorites.contains(heart.checksum);
        if (word != isFavorite) {
          changes[entry.id] = (entry, isFavorite);
        }
        see(heart);
      }
    }
    if (changes.isNotEmpty) {
      await library.edit((now) {
        for (final (entry, isFavorite) in changes.values) {
          library.notes.setPhoto(entry, 'favorite', isFavorite, now);
        }
      });
    }
    if (hasNews) {
      await _save();
    }
    return {
      for (final (heart, entry) in known)
        if (_seen[heart.id] case final seen?)
          if (_word(entry) case final bool word when word != (seen.wrote ?? seen.isFavorite)) heart.id: word,
    };
  }

  /// The gallery has these now.
  Future<void> wrote(Map<String, bool> hearts) async {
    hearts.forEach((id, isFavorite) {
      if (_seen[id] case final seen?) {
        _seen[id] = (
          checksum: seen.checksum,
          isFavorite: seen.isFavorite,
          wrote: isFavorite == seen.isFavorite ? null : isFavorite,
        );
      }
    });
    await _save();
  }
}
