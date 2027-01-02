part of 'drime_server.dart';

/// Photos as the editor left them. The recipe is kept next to the albums and captions, and the picture that is made from
/// it and the original lies in Drime as a file of its own, beside the original (`EditedFile`). The original stays as it is.
extension _Edits on DrimeServer {
  SavedEdit? _editOf(DrimeEntry entry) => SavedEdit.of(_notes.photo(entry, 'edits'));

  EditedFile? _editedNote(DrimeEntry entry) => EditedFile.of(_notes.photo(entry, 'editedFile'));

  /// How large the photo is as it is seen now
  ({int width, int height})? _sizeOf(DrimeEntry entry) {
    final edit = _editOf(entry);
    return switch (details.of(entry)) {
      // how a later version of the app cut it is not known
      _ when edit != null && edit.recipe == null => null,
      DrimeDetails(:final width?, :final height?) =>
        edit?.recipe?.size(width, height) ?? (width: width, height: height),
      _ => null,
    };
  }

  /// With `recipe`: makes the edited picture and then keeps the recipe; an empty one brings the original back. Without:
  /// says what was done to the photo. `isUnknown`: by a later version of the app, so it takes `replace` to save over it.
  Future<void> _edits(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final item = _items([body['id']]).firstOrNull;
    if (item == null) {
      throw const DrimeException(404, 'Not in the library.');
    }
    final entry = _visible(item.entry.id);
    bool isUnknown() => _editOf(entry) != null && _editOf(entry)!.recipe == null;
    if (body.containsKey('recipe')) {
      final edit = SavedEdit.of(body['recipe']);
      if (item.isVideo || item.isTrashed || edit != null && edit.recipe == null) {
        throw const DrimeException(400, 'This can’t be edited.');
      }
      void ask() {
        if (isUnknown() && body['replace'] != true) {
          throw const DrimeException(409, 'This photo was edited with a newer version of Fotos. Nothing was changed.');
        }
      }

      ask();
      final recipe = edit?.recipe;
      if (recipe != null) {
        await _makeEdited(entry, recipe);
      }
      ask();
      _editedHere.add(entry.id);
      await library.edit((now) => _notes.setPhoto(entry, 'edits', recipe?.toJson(), now));
      _tellChange();
      unawaited(_sendEdit(entry.id).catchError((_) {}));
    }
    return DrimeServer._reply(request, {'recipe': _editOf(entry)?.recipe?.toJson(), 'isUnknown': isUnknown()});
  }

  // Photos that another app changed in place on this phone

  static const _original = 'original';
  static const _lastEdit = 'edit';

  DrimeSet? _stackWith(int entry) =>
      _notes.sets(DrimeNotes.stacks).where((stack) => library.membersOf(stack).contains(entry)).firstOrNull;

  /// The version Drime has of a photo that was changed since. One that is hidden or was deleted has nothing to do with it.
  DrimeItem? _before(int? id) {
    final item = id == null ? null : library.item(id);
    return item != null && _isOpen(item) ? item : null;
  }

  /// An edited photo is named after the first version of it (`BackupEngine.editedName` of the iPhone app).
  String _nameAfter(DrimeItem? before, String name) {
    if (before == null) {
      return name;
    }
    final original = switch (_stackWith(before.entry.id)?[_original]) {
      final num id => library.item(id.toInt()),
      _ => null,
    };
    final dot = name.lastIndexOf('.');
    return DrimeLibrary.editedName((original ?? before).entry.name, dot < 0 ? 'jpg' : name.substring(dot + 1));
  }

  /// [entry] is what the photo looks like now: it is shown instead of the version [before], with its caption, favorite and
  /// albums. The first version always stays. The last edit goes to Drime's trash, as in the iPhone app (`backupEdit`),
  /// unless another photo needs it ([isNeeded]) or another device may show it.
  Future<void> _takePlace(DrimeEntry entry, DrimeItem before, {required bool isNeeded}) async {
    final old = before.entry;
    if (entry.id == old.id || entry.fileHash != null && entry.fileHash == old.fileHash) {
      return;
    }
    var stack = _stackWith(old.id);
    final original = (stack?[_original] as num?)?.toInt() ?? old.id;
    final last = switch (stack?[_lastEdit]) {
      final num id => library.item(id.toInt()),
      _ => null,
    };
    final isBack = entry.id == original;
    final goes =
        !isBack &&
        !isNeeded &&
        last != null &&
        !last.isTrashed &&
        last.entry.id != entry.id &&
        last.entry.id != original &&
        library.devices.others.isEmpty &&
        entry.fileHash != null &&
        (await library.stillHolds({entry.id: entry.fileHash!})).contains(entry.id);
    await library.edit((now) {
      stack = _stackWith(old.id) ?? _notes.create(DrimeNotes.stacks, now);
      final id = stack!.id;
      for (final other in _notes.sets(DrimeNotes.stacks)) {
        if (other.id != id && library.membersOf(other).contains(entry.id)) {
          library.setMember(DrimeNotes.stacks, other.id, entry.id, false, now);
        }
      }
      for (final member in {original, old.id, entry.id}) {
        library.setMember(DrimeNotes.stacks, id, member, true, now);
      }
      if (goes) {
        library.setMember(DrimeNotes.stacks, id, last.entry.id, false, now);
      }
      _notes.setField(DrimeNotes.stacks, id, 'cover', entry.id, now);
      _notes.setField(DrimeNotes.stacks, id, _original, original, now);
      _notes.setField(DrimeNotes.stacks, id, _lastEdit, isBack ? last?.entry.id : entry.id, now);
      for (final field in const ['favorite', 'description', 'rating', 'taken', 'place']) {
        if (_notes.timeOf(old, field) != null) {
          _notes.setPhoto(entry, field, _notes.photo(old, field), now);
        }
      }
      for (final album in _notes.sets(DrimeNotes.albums)) {
        if (library.membersOf(album).contains(old.id)) {
          library.setMember(DrimeNotes.albums, album.id, entry.id, true, now);
          library.setMember(DrimeNotes.albums, album.id, old.id, false, now);
        }
      }
    });
    if (goes) {
      await library.trash([last.entry.id]);
    }
    _tellChange();
  }

  /// What is not in Drime yet: edits made without a connection, and those of earlier versions, which kept the recipe only.
  Future<void> _sendEdits() async {
    if (_account == null) {
      return;
    }
    for (final item in library.items) {
      if (_notes.photo(item.entry, 'edits') == null && _notes.photo(item.entry, 'editedFile') == null) {
        continue;
      }
      if (_isLeftToOthers(item.entry)) {
        continue;
      }
      if (!await details.isFree()) {
        return;
      }
      try {
        await _sendEdit(item.entry.id);
      } on DrimeException catch (error) {
        if (error.status == 0 || error.status == 401 || error.status >= 429) {
          return;
        }
      } on IOException {
        return;
      }
    }
  }

  /// The device where a photo was edited sends the picture as well: two of them would be two photos. This one does it only
  /// when nothing came for a day.
  bool _isLeftToOthers(DrimeEntry entry) {
    final edited = _notes.timeOf(entry, 'edits');
    return library.devices.others.isNotEmpty &&
        !_editedHere.contains(entry.id) &&
        edited != null &&
        DateTime.now().difference(edited) < const Duration(days: 1);
  }

  /// Brings the edited picture in Drime in line with the edit. One at a time for each photo.
  Future<void> _sendEdit(int id) => _sendingEdits[id] ??= _sendEditNow(id).whenComplete(() {
    unawaited(_sendingEdits.remove(id));
  });

  Future<void> _sendEditNow(int id) async {
    final account = _account?.id;
    // (another edit can come while this one is on its way)
    for (var round = 0; round < 5; round++) {
      final item = library.item(id);
      if (item == null || item.isTrashed || item.isVideo || account == null || _account?.id != account) {
        return;
      }
      final entry = item.entry;
      final edit = _editOf(entry);
      final recipe = edit?.recipe;
      if (edit != null && recipe == null) {
        return;
      }
      Future<void> note(EditedFile file, [DrimeEntry? sent]) => library.edit((now) {
        _notes.setPhoto(entry, 'editedFile', file.toJson(), now);
        if (sent != null && item.isHidden) {
          library.hidden.set(sent, true, now);
        }
      });
      final noted = _editedNote(entry);
      final before = {
        ...?noted?.old,
        if (noted != null && noted.entry != 0) noted.entry else ?_arrived(entry, noted)?.id,
      }.toList();
      if (recipe == null) {
        if (noted != null && noted.key.isNotEmpty) {
          await note(EditedFile(old: before));
        }
        return _dropOld(entry);
      }
      if (noted != null && noted.key == edit!.key && noted.entry != 0) {
        return _dropOld(entry);
      }
      final file = await _makeEdited(entry, recipe);
      final hash = '${await sha256.bind(file.openRead()).first}';
      if (_editOf(entry)?.key != edit!.key) {
        continue;
      }
      final there = library.editedFile(id);
      final known = noted?.hash == hash && there?.fileHash == hash ? there : null;
      await note(EditedFile(hash: hash, key: edit.key, old: before));
      final size = _sizeOf(entry);
      final place = _place(item);
      final sent =
          known ??
          await library.sendEdited(item, (
            file: file,
            name: DrimeLibrary.editedName(entry.name),
            album: null,
            taken: library.takenOf(item),
            isDated: true,
            latitude: place?.latitude,
            longitude: place?.longitude,
            width: size?.width,
            height: size?.height,
            checksum: null,
          ));
      if (_account?.id != account) {
        return;
      }
      if (_editedNote(entry)?.hash == hash) {
        await note(EditedFile(entry: sent.id, hash: hash, key: edit.key, old: before), sent);
      } else {
        // another phone was faster
        await library.trash([sent.id]);
      }
    }
  }

  /// The edited picture that was sent, but Drime's answer never came: found by its content. Only a file with the name this app
  /// gives it: a photo of its own can have the same content.
  DrimeEntry? _arrived(DrimeEntry entry, EditedFile? noted) {
    if (noted == null || noted.entry != 0 || noted.hash.isEmpty) {
      return null;
    }
    final file = library.editedFile(entry.id);
    final name = DrimeLibrary.editedName(entry.name);
    return file != null && _withoutCounter(file.name) == name ? file : null;
  }

  static String _withoutCounter(String name) => name.replaceFirst(RegExp(r' \(\d+\)(?=\.[^.]*$)'), '');

  /// To Drime's trash with the files of earlier edits. Only what the app itself noted as such, and only as long as no
  /// other device is known: it may be the one that made or shows them.
  Future<void> _dropOld(DrimeEntry entry) async {
    if (library.devices.others.isNotEmpty) {
      return;
    }
    final there = [
      for (final file in library.oldEditedFiles(entry.id))
        if (file.deletedAt == null) file.id,
    ];
    if (there.isNotEmpty) {
      await library.trash(there);
    }
  }

  /// The picture as it looks now. null: only a later version of the app can make it, and it is not in Drime.
  Future<File?> _finished(DrimeEntry entry, SavedEdit edit) async {
    if (edit.recipe case final recipe?) {
      return _makeEdited(entry, recipe);
    }
    final picture = library.editedFile(entry.id);
    if (picture == null) {
      return null;
    }
    final file = File('${_edited.path}/${entry.id}-${entry.size}-${edit.key}-${picture.id}.jpg');
    return file.existsSync()
        ? file
        : _editing[file.path] ??=
              () async {
                await _edited.create(recursive: true);
                final partial = File('${file.path}.new');
                await (await api.download(picture.hash)).pipe(partial.openWrite());
                if (await partial.length() != picture.size) {
                  await partial.delete();
                  throw const DrimeException(0, 'The connection to Drime was lost.');
                }
                return partial.rename(file.path);
              }().whenComplete(() {
                unawaited(_editing.remove(file.path));
              });
  }

  Future<File> _makeEdited(DrimeEntry entry, EditRecipe recipe) {
    final file = File('${_edited.path}/${entry.id}-${entry.size}-${recipe.key}.jpg');
    if (file.existsSync()) {
      return Future.value(file);
    }
    return _editing[file.path] ??= _makeEditedNow(entry, recipe, file).whenComplete(() {
      unawaited(_editing.remove(file.path));
    });
  }

  Future<File> _makeEditedNow(DrimeEntry entry, EditRecipe recipe, File file) async {
    await _edited.create(recursive: true);
    // those of earlier edits, but not what another edit of the same photo is making right now
    await for (final old in _edited.list()) {
      if (old.path.startsWith('${_edited.path}/${entry.id}-') && !_editing.keys.any(old.path.startsWith)) {
        try {
          await old.delete();
        } on PathNotFoundException {
          // the other edit was done with it
        }
      }
    }
    final edit = this.edit;
    final partial = File('${file.path}.new');
    final original = File('${file.path}.original');
    final localId = _smart?.phone.localIds()[library.item(entry.id)?.checksum];
    try {
      var isDone = localId != null && edit != null && await edit((localId: localId, path: null), recipe, partial.path);
      if (!isDone) {
        await (await api.download(entry.hash)).pipe(original.openWrite());
        if (await original.length() != entry.size) {
          throw const DrimeException(0, 'The connection to Drime was lost.');
        }
        isDone = edit != null && await edit((localId: null, path: original.path), recipe, partial.path);
      }
      if (!isDone) {
        throw const DrimeException(415, 'This phone can’t edit this photo.');
      }
      return await partial.rename(file.path);
    } finally {
      for (final rest in [partial, original]) {
        if (rest.existsSync()) {
          await rest.delete();
        }
      }
    }
  }

  /// false: there is no such picture
  Future<bool> _editedPicture(HttpRequest request, DrimeEntry entry, SavedEdit edit, {required bool isSmall}) async {
    var file = await _finished(entry, edit);
    if (file == null) {
      return false;
    }
    final phone = _smart?.phone;
    if (isSmall && phone != null) {
      final small = File('${file.path}.small');
      if (!small.existsSync()) {
        final picture = await phone.jpeg((
          localId: null,
          isVideo: false,
          path: file.path,
          bytes: null,
          video: null,
        ), 512);
        if (picture != null) {
          final partial = File('${small.path}.${DrimeOAuth.random(6)}');
          await partial.writeAsBytes(picture);
          await partial.rename(small.path);
        }
      }
      file = small.existsSync() ? small : file;
    }
    request.response.headers
      ..set(HttpHeaders.contentTypeHeader, 'image/jpeg')
      // the address of an original says nothing about the edit
      ..set(HttpHeaders.cacheControlHeader, isSmall ? 'private, max-age=31536000, immutable' : 'no-store')
      ..contentLength = await file.length();
    await request.response.addStream(file.openRead());
    await request.response.close();
    return true;
  }
}
