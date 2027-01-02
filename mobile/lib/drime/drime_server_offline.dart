part of 'drime_server.dart';

/// Offline Previews: a small picture of photos that are only in Drime, kept for good, so that the library can be looked
/// through without a connection, as the iPhone app's `OfflineStore` keeps them. The app says which ones.
extension _Offline on DrimeServer {
  /// The longer side of those made here, where Drime has no small picture of its own
  static const _edge = 320;

  /// (another size is another content)
  String _keptName(DrimeEntry entry) => '${entry.id}-${entry.size}';

  File? _keptPicture(DrimeEntry entry) => offlinePictures.existing(_keptName(entry));

  /// `ids`: the photos asked about; with `keep` their pictures are kept first, with `clear` everything kept goes
  /// instead. Answers which of them are kept now (`ids`) and how much room all that is kept takes (`bytes`).
  Future<void> _offline(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final ids = (body['ids'] as List? ?? const []).cast<String>();
    if (body['clear'] == true) {
      await offlinePictures.clear();
    } else if (body['keep'] == true) {
      var next = 0;
      Future<void> worker() async {
        while (next < ids.length) {
          await _keep(ids[next++]);
        }
      }

      await Future.wait([for (var i = 0; i < 5; i++) worker()]);
    }
    await DrimeServer._reply(request, {
      'ids': [
        for (final id in ids)
          if (DrimeServer._entryId(id) case final entry?)
            if (library.item(entry) case final item? when _keptPicture(item.entry) != null) id,
      ],
      'bytes': offlinePictures.bytes,
    });
  }

  /// Whatever fails is tried again another time.
  Future<void> _keep(String asset) async {
    final id = DrimeServer._entryId(asset);
    final item = id == null ? null : library.item(id);
    if (item == null || item.isTrashed || _keptPicture(item.entry) != null) {
      return;
    }
    final entry = item.entry;
    try {
      // an edited photo is shown as it was left: that picture is made and kept as well
      if (_editOf(entry) case final edit?) {
        await _finished(entry, edit);
      }
      await offlinePictures.put(_keptName(entry), (path) => _writeSmall(entry, path));
    } on Exception catch (error) {
      _log.fine('No preview could be kept: ${errorKind(error)}');
    }
  }

  Future<bool> _writeSmall(DrimeEntry entry, String path) async {
    final thumbnail = entry.thumbnail;
    if (thumbnail != null) {
      try {
        await (await api.thumbnail(thumbnail)).pipe(File(path).openWrite());
        return true;
      } on DrimeException catch (error) {
        if (error.status == 0 || error.status == 401 || error.status >= 429) {
          rethrow;
        }
      }
      // the address of Drime's picture can have run out
      final fresh = (await library.renewed(entry.id)).thumbnail;
      if (fresh != null && fresh != thumbnail) {
        await (await api.thumbnail(fresh)).pipe(File(path).openWrite());
        return true;
      }
    }
    if (DrimeMedia.isVideo(entry)) {
      final picture = await _makePicture(entry);
      await picture?.copy(path);
      return picture != null;
    }
    // Drime made none: one is made of the original
    final make = shrink;
    if (make == null) {
      return false;
    }
    final original = File('$path.original');
    try {
      await (await api.download(entry.hash)).pipe(original.openWrite());
      return await make(original.path, path, _edge);
    } finally {
      if (original.existsSync()) {
        await original.delete();
      }
    }
  }
}
