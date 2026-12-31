part of 'drime_server.dart';

/// Files in Drime with the same content. One stays, with what was said about the others; those go to Drime's trash.
/// Only exact copies: pictures that just look alike can each be worth keeping.
extension _Duplicates on DrimeServer {
  /// Without a body: the groups, the copy to keep first. With `keep` and `remove`: merges them.
  Future<void> _duplicates(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    if (body['keep'] case final String keep) {
      await _merge(_items([keep]).firstOrNull, _items(body['remove']));
      _tellChange();
      return DrimeServer._reply(request, const <String, Object?>{});
    }
    return DrimeServer._reply(request, {
      'groups': [
        for (final group in _copies())
          [
            for (final item in group)
              {'id': DrimeServer.assetId(item.entry.id), 'folder': item.folder ?? '', 'size': item.entry.size},
          ],
      ],
    });
  }

  /// What left this phone (`ids`, all of it). Answers which of it Drime no longer has, until the person took note
  /// (`isSeen`).
  Future<void> _freed(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    if (body['isSeen'] == true) {
      library.forgetLost();
    }
    if (body['ids'] case final List<dynamic> ids) {
      await library.setFreed({for (final id in ids) ?DrimeServer._entryId('$id')});
    }
    await DrimeServer._reply(request, {'lost': library.lost.map(DrimeServer.assetId).toList()});
  }

  /// Everything there is, for "Restore Originals". Hidden photos are only counted: they would be seen on the phone.
  Future<void> _originals(HttpRequest request) async {
    await library.refresh();
    // (told apart by their folders: a name can change while the photos come back)
    final devices = library.devices.choices;
    var hidden = 0;
    final originals = <Map<String, Object?>>[];
    for (final item in library.items) {
      if (item.isTrashed) {
        continue;
      }
      if (item.isHidden) {
        hidden += item.isMotion ? 0 : 1;
        continue;
      }
      originals.add({
        'id': DrimeServer.assetId(item.entry.id),
        'name': item.entry.name,
        'device': DrimeDevices.choiceOf(item.folder ?? '', devices)?.folder ?? (item.folder ?? '').split('/').first,
        'size': item.entry.size,
        'taken': item.taken.millisecondsSinceEpoch,
        'sha256': item.entry.fileHash,
      });
    }
    return DrimeServer._reply(request, {
      'own': library.devices.ownFolder ?? '',
      'names': {for (final device in devices) device.folder: device.name},
      'hidden': hidden,
      'items': originals,
    });
  }

  List<List<DrimeItem>> _copies() {
    final groups = <String, List<DrimeItem>>{};
    for (final item in library.items) {
      if (_isOpen(item) && item.entry.fileHash != null) {
        (groups[_content(item)] ??= []).add(item);
      }
    }
    int albums(DrimeItem item) =>
        _notes.sets(DrimeNotes.albums).where((album) => album.photos.contains(item.entry.id)).length;
    int rank(DrimeItem item) =>
        (_notes.photo(item.entry, 'favorite') == true ? 50 : 0) +
        (_notes.photo(item.entry, 'description') != null ? 25 : 0) +
        albums(item);
    final found = groups.values.where((group) => group.length > 1).toList()
      ..sort((a, b) => _taken(b.first).compareTo(_taken(a.first)));
    for (final group in found) {
      final ranks = {for (final item in group) item: rank(item)};
      // otherwise the one that has been there longest
      group.sort((a, b) => ranks[a] != ranks[b] ? ranks[b]! - ranks[a]! : a.entry.id - b.entry.id);
    }
    return found;
  }

  /// The same picture with another motion, or edited in another way, is something else.
  String _content(DrimeItem item) => [
    for (final file in _files(item)) '${file.fileHash ?? file.id}/${file.size}',
    ?_editOf(item.entry)?.key,
  ].join(' ');

  Future<void> _merge(DrimeItem? keep, List<DrimeItem> others) async {
    if (keep == null ||
        others.isEmpty ||
        keep.entry.fileHash == null ||
        others.any((item) => item.entry.id == keep.entry.id) ||
        [keep, ...others].any((item) => !_isOpen(item) || _content(item) != _content(keep))) {
      throw const DrimeException(409, 'These are no longer the same. Nothing was removed.');
    }
    // Drime reads the copy that stays, and compares it
    for (final file in _files(keep)) {
      if (file.fileHash == null || await library.isTrashed(file.id) || !await api.verify(file.id, file.fileHash!)) {
        throw const DrimeException(409, 'Drime couldn’t confirm the copy that stays. Nothing was removed.');
      }
    }

    // First what is known about the others: should the app end now, nothing is lost.
    await library.edit((now) {
      void note(String field, Object? value) => _notes.setPhoto(keep.entry, field, value, now);
      Object? first(String field) => others.map((item) => _notes.photo(item.entry, field)).nonNulls.firstOrNull;
      if (others.any((item) => _notes.photo(item.entry, 'favorite') == true) &&
          _notes.photo(keep.entry, 'favorite') != true) {
        note('favorite', true);
      }
      final captions = {
        for (final item in [keep, ...others])
          if ('${_notes.photo(item.entry, 'description') ?? ''}'.trim() case final text when text.isNotEmpty) text,
      };
      if (captions.isNotEmpty && captions.join('\n') != _notes.photo(keep.entry, 'description')) {
        note('description', captions.join('\n'));
      }
      for (final field in ['place', 'taken', 'rating']) {
        if (_notes.photo(keep.entry, field) == null) {
          if (first(field) case final value?) {
            note(field, value);
          }
        }
      }
      for (final album in _notes.sets(DrimeNotes.albums)) {
        final photos = album.photos;
        if (!photos.contains(keep.entry.id) && others.any((item) => photos.contains(item.entry.id))) {
          _notes.setMember(DrimeNotes.albums, album.id, keep.entry.id, true, now);
        }
      }
    });
    await library.trash(others.map((item) => item.entry.id));
  }
}
