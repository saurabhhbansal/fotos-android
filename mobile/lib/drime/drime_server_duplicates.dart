part of 'drime_server.dart';

/// Files in Drime with the same content. One stays, with what was said about the others; those go to Drime's trash.
/// Only exact copies: pictures that just look alike can each be worth keeping.
extension _Duplicates on DrimeServer {
  /// Without a body: the groups, the copy to keep first. With `keep` and `remove`: merges them.
  Future<void> _duplicates(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    if (body['keep'] case final String keep) {
      List<DrimeItem> files(List<dynamic> ids) => [
        for (final id in ids)
          if (DrimeServer._entryId('$id') case final entry?) ?library.file(entry),
      ];
      await _merge(files([keep]).firstOrNull, files(body['remove'] as List? ?? const []));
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
  /// (`isSeen`), and of which it holds nothing at all (`gone`, for `SmallCopies.showAlone`).
  Future<void> _freed(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    if (body['isSeen'] == true) {
      library.forgetLost();
    }
    if (body['ids'] case final List<dynamic> ids) {
      await library.setFreed({for (final id in ids) ?DrimeServer._entryId('$id')});
    }
    await DrimeServer._reply(request, {
      'lost': library.lost.map(DrimeServer.assetId).toList(),
      'gone': library.gone.map(DrimeServer.assetId).toList(),
      'knowsAll': library.knowsAll,
    });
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
      // (the video of a Live Photo goes with its photo)
      if (item.isMotion) {
        continue;
      }
      if (item.isHidden) {
        hidden++;
        continue;
      }
      final motion = item.motionId == null ? null : library.item(item.motionId!);
      final folder = item.folder ?? '';
      final device = DrimeDevices.choiceOf(folder, devices)?.folder ?? folder.split('/').first;
      originals.add({
        'id': DrimeServer.assetId(item.entry.id),
        'name': item.entry.name,
        'device': device,
        'size': item.entry.size,
        'taken': _taken(item).millisecondsSinceEpoch,
        'sha256': item.entry.fileHash,
        'edited': _editOf(item.entry) != null,
        'album': _albumBelow(folder, device),
        if (motion != null)
          'motion': {
            'id': DrimeServer.assetId(motion.entry.id),
            'name': motion.entry.name,
            'size': motion.entry.size,
            'sha256': motion.entry.fileHash,
          },
      });
    }
    return DrimeServer._reply(request, {
      'own': library.devices.ownFolder ?? '',
      'names': {for (final device in devices) device.folder: device.name},
      'hidden': hidden,
      'items': originals,
    });
  }

  /// The phone folder a file was filed under: the one right below that of its device. Folders by year are none.
  static String? _albumBelow(String folder, String device) {
    if (device.isEmpty || !folder.startsWith('$device/')) {
      return null;
    }
    final album = folder.substring(device.length + 1).split('/').first;
    return RegExp(r'^\d{4}').hasMatch(album) ? null : album;
  }

  List<List<DrimeItem>> _copies() {
    final groups = <String, List<DrimeItem>>{};
    for (final item in library.files) {
      if (_isOpen(item) && item.entry.fileHash != null) {
        (groups[_content(item)] ??= []).add(item);
      }
    }
    // (what was said about one of them counts for all: the first is the one that has been there longest)
    final found = groups.values.where((group) => group.length > 1).toList()
      ..sort((a, b) => _taken(b.first).compareTo(_taken(a.first)));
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

    // Favorite, caption, date and place go by the content. In albums and stacks the one that stays is noted itself, also
    // for older versions of the app.
    await library.edit((now) {
      final photo = library.item(keep.entry.id)!.entry.id;
      for (final kind in const [DrimeNotes.albums, DrimeNotes.stacks]) {
        for (final set in _notes.sets(kind)) {
          if (library.membersOf(set).contains(photo) &&
              !set.said.any((said) => said.isIn && said.entry == keep.entry.id)) {
            library.setMember(kind, set.id, keep.entry.id, true, now);
          }
        }
      }
    });
    await library.trash(others.map((item) => item.entry.id), withCopies: false);
  }
}
