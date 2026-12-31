part of 'drime_server.dart';

/// Photos worth another look, a different set each day
extension _Featured on DrimeServer {
  /// Nobody wants to be shown these without asking for them.
  static const _unwanted = [
    'a wound',
    'a close-up of an injury',
    'an identity card',
    'a passport',
    'a patient in a hospital',
    'a letter',
    'a document',
    'a form',
    'an invoice',
    'a receipt',
    'a QR code',
    'a screenshot of a phone',
  ];

  /// With `remove`: photos the person doesn't want to see here again.
  Future<void> _featured(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    if (body['remove'] case final List<dynamic> ids) {
      _notFeatured.addAll(ids.map((id) => DrimeServer._entryId('$id')).nonNulls);
      await _save();
      return DrimeServer._reply(request, const <String, Object?>{});
    }
    return DrimeServer._reply(request, {
      'ids': [for (final entry in await _pickFeatured()) DrimeServer.assetId(entry)],
    });
  }

  Future<List<int>> _pickFeatured() async {
    final smart = _smart;
    final out = {..._notFeatured, ..._leftOut()};
    if (smart != null) {
      for (final sight in _unwanted) {
        if (await smart.looker.sentence('a photo of $sight') case final wanted?) {
          out.addAll(smart.store.like(wanted).keys);
        }
      }
      for (final person in smart.store.people().where((person) => person.isHidden)) {
        out.addAll(smart.store.faces(person: person.id, withVectors: false).map((face) => face.photo));
      }
    }
    final texts = smart?.store.texts ?? const <int, String>{};
    final now = DateTime.now();
    return FeaturedRules.pick([
      for (final item in library.items)
        if (item.entry.id case final entry
            when !out.contains(entry) &&
                _isOpen(item) &&
                _visibility(item) == _timeline &&
                !DrimeMedia.isVideo(item.entry) &&
                !'${item.folder ?? ''}/${item.entry.name}'.toLowerCase().contains('screenshot') &&
                !FeaturedRules.isTextHeavy(texts[entry] ?? '') &&
                // what nobody has looked at yet could be anything, unless the person likes it
                (_isFavorite(item) || smart?.store.vector(entry) != null))
          (id: entry, date: _taken(item), isFavorite: _isFavorite(item)),
    ], seed: now.toIso8601String().substring(0, 10));
  }
}
