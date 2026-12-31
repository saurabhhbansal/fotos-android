import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/infrastructure/repositories/widget_picture.repository.dart';

/// The widgets run while the app doesn't, and Drime can only be asked through the app. So the app lays out some pictures
/// for them in a folder (read by `WidgetPack.kt`): small ones from Drime, and where the originals are on the phone.
class WidgetFeeder {
  static const setSize = 20;
  static const daySize = 5;

  /// Memories are laid out for a few days, as the app may not be opened every day.
  static const days = 4;

  /// What a new widget shows: favorites, and where there are only a few of them others that are fit to be seen
  static const start = 'START';
  static const startSize = 10;
  static const fewFavorites = 6;

  static const all = 'ALL';
  static const favorites = 'FAVORITES';

  final Directory directory;
  final WidgetPictureRepository pictures;

  /// Writes the small picture of an item to a file.
  final Future<void> Function(String id, File file) download;

  /// Which of these may be shown without having been chosen: no documents, wounds, screenshots or people who are not featured
  final Future<Set<String>> Function(Iterable<String> ids) fit;

  const WidgetFeeder({required this.directory, required this.pictures, required this.download, required this.fit});

  /// Some of these that are [fit] to be seen by anybody who looks at the phone
  Future<List<WidgetPicture>> _fit(List<WidgetPicture> pictures, int count) async {
    if (pictures.isEmpty) {
      return const [];
    }
    final those = await fit(pictures.map((picture) => picture.id));
    return pictures.where((picture) => those.contains(picture.id)).take(count).toList();
  }

  File get _index => File('${directory.path}/pictures.json');

  Future<Map<String, dynamic>?> read() async {
    try {
      return jsonDecode(await _index.readAsString()) as Map<String, dynamic>;
    } on Exception {
      return null;
    }
  }

  Future<void> _write(Map<String, dynamic> index) async {
    await directory.create(recursive: true);
    // first the list, then what is no longer on it
    final partial = File('${_index.path}.new');
    await partial.writeAsString(jsonEncode(index), flush: true);
    await partial.rename(_index.path);
    final keep = {
      _index.path,
      for (final picture in (index['pictures'] as Map).values) _file((picture as Map)['file'] as String).path,
    };
    await for (final entry in directory.list()) {
      if (!keep.contains(entry.path)) {
        await entry.delete(recursive: true);
      }
    }
  }

  File _file(String name) => File('${directory.path}/$name');

  static String day(DateTime date) => '$date'.substring(0, 10);

  /// `chosen`: albums that a widget shows. Does nothing if what lies there is younger than [age].
  Future<bool> fill(Set<String> chosen, {Duration age = Duration.zero, DateTime? time}) async {
    final now = time ?? DateTime.now();
    final old = await read();
    if (old != null) {
      final made = DateTime.fromMillisecondsSinceEpoch(old['made'] as int);
      final isComplete = chosen.every((album) => (old['sets'] as Map).containsKey(album));
      if (isComplete && now.difference(made).abs() < age) {
        return false;
      }
    }
    final albums = await pictures.albums();
    final liked = await pictures.favorites(setSize);
    // (many are asked about, as some are left out)
    final others = await _fit(await pictures.any(5 * setSize), setSize);
    final likedIds = {for (final picture in liked) picture.id};
    final sets = {
      start: [
        ...liked.take(startSize),
        if (liked.length < fewFavorites)
          ...others.where((picture) => !likedIds.contains(picture.id)).take(startSize - liked.length),
      ],
      all: others,
      favorites: liked,
      for (final album in albums)
        if (chosen.contains(album.id)) album.id: await pictures.ofAlbum(album.id, setSize),
    };
    final memories = {
      for (var i = 0; i < days; i++)
        if (DateTime(now.year, now.month, now.day + i) case final date)
          day(date): await _fit(await pictures.onThisDay(date, 10 * daySize), daySize),
    };
    final laid = <String, Map<String, Object?>>{};
    final wanted = {
      for (final set in [...sets.values, ...memories.values])
        for (final picture in set) picture.id: picture,
    };
    for (final picture in wanted.values) {
      final file = _file(picture.file);
      if (!file.existsSync()) {
        await directory.create(recursive: true);
        final partial = File('${file.path}.new');
        try {
          await download(picture.id, partial);
          await partial.rename(file.path);
        } on Exception {
          if (picture.localId == null) {
            continue;
          }
        }
      }
      laid[picture.id] = {'file': picture.file, 'local': ?picture.localId};
    }
    await _write({
      'made': now.millisecondsSinceEpoch,
      'albums': [
        for (final album in albums) {'id': album.id, 'name': album.name},
      ],
      'sets': {
        for (final MapEntry(:key, :value) in sets.entries)
          key: [
            for (final picture in value)
              if (laid.containsKey(picture.id)) picture.id,
          ],
      },
      'memories': {
        for (final MapEntry(:key, :value) in memories.entries)
          key: [
            for (final picture in value)
              if (laid.containsKey(picture.id)) {'id': picture.id, 'year': picture.year},
          ],
      },
      'pictures': laid,
    });
    // hidden or deleted while the pictures were fetched
    await check();
    return true;
  }

  /// Takes away what was hidden, deleted or excluded since. Whether there was anything.
  Future<bool> check() async {
    final index = await read();
    if (index == null) {
      return false;
    }
    final laid = index['pictures'] as Map<String, dynamic>;
    final (:showable, :pickable) = await pictures.check(laid.keys);
    var isChanged = false;
    void keep(List<dynamic> list, Set<String> those, String Function(dynamic entry) id) {
      final before = list.length;
      list.removeWhere((entry) => !those.contains(id(entry)));
      isChanged |= list.length != before;
    }

    final sets = index['sets'] as Map<String, dynamic>;
    final liked = (sets[favorites] as List? ?? const []).cast<String>().where(showable.contains).toSet();
    for (final MapEntry(:key, :value) in sets.entries) {
      final those = switch (key) {
        all => pickable,
        start => {...pickable, ...liked},
        _ => showable,
      };
      keep(value as List, those, (entry) => entry as String);
    }
    for (final memory in (index['memories'] as Map<String, dynamic>).values) {
      keep(memory as List, pickable, (entry) => (entry as Map)['id'] as String);
    }
    laid.removeWhere((id, _) => !showable.contains(id));
    if (isChanged) {
      await _write(index);
    }
    return isChanged;
  }

  Future<void> clear() async {
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  }
}
