part of 'drime_server.dart';

/// This phone among the devices of the library: its name, its library and its folder in Drime (see [DrimeDevices])
extension _Devices on DrimeServer {
  DrimeDevices get _own => library.devices;

  Future<void> _device(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    switch (body['action']) {
      case 'look':
        await _own.look();
      case 'rename':
        await _own.rename('${body['name']}');
        _tellDevices();
      case 'libraries':
        final spaces = _isFreshLibrary ? await api.workspaces() : const <DrimeWorkspace>[];
        return DrimeServer._reply(request, {
          'libraries': [
            for (final space in spaces) {'id': space.id, 'name': space.name},
          ],
        });
      case 'library':
        await _inTurn(() => _chooseLibrary(body['id'] as int));
      case 'answer':
        await _answerFolder(body['folder'] as String?);
      case 'folders':
        return DrimeServer._reply(request, await _foldersIn(body['id'] as int?));
      case 'make':
        final name = LocationRules.typed('${body['name']}')?.join('-');
        if (name == null) {
          throw const DrimeException(400, 'This name can’t be used for a folder.');
        }
        final parent = body['parent'] as int?;
        final folder = await api.folder(name, parent == null ? null : await api.entry(parent));
        return DrimeServer._reply(request, {'id': folder.id, 'name': folder.name});
      case 'type':
        return DrimeServer._reply(request, await _typed('${body['path']}'));
      case 'choose':
        if (await _choose(body) case final other?) {
          return DrimeServer._reply(request, {'takenBy': other});
        }
      case 'sort':
        await _own.sortInto(BackupFolders.values.byName('${body['sort']}'));
      case 'photos':
        return DrimeServer._reply(request, _photosFrom('${body['id']}'));
    }
    return DrimeServer._reply(request, _deviceState);
  }

  Map<String, Object?> get _deviceState => {
    'name': _own.name,
    'path': _own.path,
    'sort': _own.sort.name,
    'library': _own.libraryName,
    'isAsked': _own.isAsked,
    'isFurther': _own.isFurther,
    'isMissing': _own.isMissing,
    'others': [
      for (final device in _own.others)
        {
          'id': device.id,
          'name': device.name.isEmpty ? device.model : device.name,
          'hasFolder': device.folderId != null && device.folderPath != null,
        },
    ],
    'loose': _own.loose,
    'choices': [
      for (final choice in _own.choices) {'id': choice.id, 'name': choice.name, 'isMine': choice.isMine},
    ],
  };

  /// Nothing of a library is on this phone yet: only then another one can be chosen.
  bool get _isFreshLibrary => !library.isListed;

  Future<void> _chooseLibrary(int id) async {
    if (!_isFreshLibrary) {
      throw const DrimeException(409, 'To change the library, sign out of Drime and sign in again.');
    }
    if (id == _own.library) {
      return;
    }
    final space = id == 0 ? null : (await api.workspaces()).where((space) => space.id == id).firstOrNull;
    if (id != 0 && space == null) {
      throw const DrimeException(404, 'This workspace is no longer there.');
    }
    // what was changed in the other one stays there
    await library.clear(account: _account?.id);
    await _own.chooseLibrary(space);
    if (_account case final account?) {
      await library.adopt(account.id);
    }
    _synced = null;
    _offered.clear();
    await _save();
  }

  /// The question about the backup was answered. [folder]: null for one of its own, a device this phone replaces, or
  /// "/name" of one in "Camera uploads" that nobody has claimed
  Future<void> _answerFolder(String? folder) async {
    if (folder != null && folder.startsWith('/')) {
      await _own.choose(0, [library.root, folder.substring(1)]);
    } else if (folder != null) {
      final other = _own.others.where((device) => device.id == folder).firstOrNull;
      final (id, path) = (other?.folderId, other?.folderPath);
      if (id == null || path == null) {
        throw const DrimeException(409, 'This device has no folder any more. Choose again.');
      }
      await _own.choose(id, path.split('/'), replaces: true);
    }
    await _own.answered();
    _tellDevices();
  }

  /// Other folders, other names: what is shown and what is in Drime catches up.
  void _tellDevices() {
    _later('Reading the library', library.refresh(force: true).then((_) => _tellChange()));
  }

  // The folder for the backup

  /// Without what can't hold a backup: the app's own folder (copies in shared albums lie in there) and folders of other
  /// people
  Future<List<DrimeEntry>> _inside(DrimeEntry? folder) async {
    var found = (await api.children(folder, type: 'folder')).where((entry) => entry.isFolder).toList();
    if (folder == null) {
      final not = {
        if (_own.library == 0)
          for (final (:entry, people: _, canAdd: _) in await api.foldersSharedWithMe()) entry.id,
        ?(await SharedAlbums.folderIn(api, create: false))?.id,
      };
      found = found.where((entry) => !not.contains(entry.id)).toList();
    }
    return found..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  static Map<String, Object?> _named(DrimeEntry folder) => {'id': folder.id, 'name': folder.name};

  Future<Map<String, Object?>> _foldersIn(int? id) async => {
    'folders': [for (final folder in await _inside(id == null ? null : await api.entry(id))) _named(folder)],
  };

  /// `way`: the folders of a typed path that are there. `missing`: the names of the others
  Future<Map<String, Object?>> _typed(String path) async {
    final names = LocationRules.typed(path);
    if (names == null) {
      throw const DrimeException(400, 'Type the names of the folders with a slash between them.');
    }
    final way = <DrimeEntry>[];
    for (final (index, name) in names.indexed) {
      final there = LocationRules.match(name, await _inside(way.lastOrNull), (entry) => entry.name);
      if (there == null) {
        if (index == 0 && await api.findFolder(name, null) != null) {
          throw const DrimeException(409, 'This folder can’t be used for the backup.');
        }
        break;
      }
      way.add(there);
    }
    return {'way': way.map(_named).toList(), 'missing': names.skip(way.length).toList()};
  }

  /// Without `id`: this phone's own folder in "Camera uploads". The name of the device whose folder it is, if nothing was
  /// chosen for that reason; `replaces`: this phone takes its place.
  Future<String?> _choose(Map<String, dynamic> body) async {
    if (body['id'] case final int id) {
      final there = await _own.locate(id);
      if (there == null) {
        throw const DrimeException(404, 'This folder is no longer in Drime.');
      }
      final replaces = body['replaces'] == true;
      if (_own.otherIn(id, there.names) case final other? when !replaces) {
        return other.name;
      }
      await _own.choose(id, there.names, replaces: replaces);
      try {
        // so that the Backup page says right away how this folder is sorted
        await _own.sortIn(there.folder.entry);
      } on DrimeException {
        // with the first upload
      }
    } else {
      await _own.chooseOwn();
    }
    _tellDevices();
    return null;
  }

  // Its photos

  Map<String, Object?> _photosFrom(String id) {
    final choices = _own.choices;
    final choice = choices.where((choice) => choice.id == id).firstOrNull;
    return {
      'isMine': choice?.isMine ?? false,
      'ids': [
        for (final item in library.items)
          if (_isOpen(item) &&
              _visibility(item) == _timeline &&
              choice != null &&
              (item.copies.isEmpty ? [item.folder ?? ''] : item.folders).any(
                (folder) => DrimeDevices.choiceOf(folder, choices)?.id == id,
              ))
            DrimeServer.assetId(item.entry.id),
      ],
    };
  }
}
