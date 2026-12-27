part of 'drime_server.dart';

/// Photos as the editor left them. Only the recipe is kept in Drime, next to the albums and captions; the picture is
/// made from it and the original when it is needed, and stays on this phone.
extension _Edits on DrimeServer {
  EditRecipe? _recipe(DrimeEntry entry) => EditRecipe.of(_notes.photo(entry, 'edits'));

  /// With `recipe`: makes the edited picture and then keeps the recipe; an empty one brings the original back. Without:
  /// says what was done to the photo.
  Future<void> _edits(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final item = _items([body['id']]).firstOrNull;
    if (item == null) {
      throw const DrimeException(404, 'Not in the library.');
    }
    final entry = _visible(item.entry.id);
    if (body.containsKey('recipe')) {
      if (_viewOnly) {
        throw const DrimeException(403, 'This phone only shows your Drime photos. It changes nothing.');
      }
      if (item.isVideo || item.isTrashed) {
        throw const DrimeException(400, 'This can’t be edited.');
      }
      final recipe = EditRecipe.of(body['recipe']);
      if (recipe != null) {
        await _makeEdited(entry, recipe);
      }
      await library.edit((now) => _notes.setPhoto(entry, 'edits', recipe?.toJson(), now));
      _tellChange();
    }
    return DrimeServer._reply(request, {'recipe': _recipe(entry)?.toJson()});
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

  Future<void> _editedPicture(HttpRequest request, DrimeEntry entry, EditRecipe recipe, {required bool isSmall}) async {
    var file = await _makeEdited(entry, recipe);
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
  }
}
