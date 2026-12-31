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

  /// With `remove`: photos the person doesn't want to see here again. With `of`: which of these may be shown on the Home
  /// Screen.
  Future<void> _featured(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    if (body['remove'] case final List<dynamic> ids) {
      final (here, inDrime) = (
        ids.where((id) => SmartIndex.isPhoneId('$id')),
        ids.map((id) => DrimeServer._entryId('$id')),
      );
      _notFeatured.addAll(inDrime.nonNulls);
      await _save();
      if (here.isNotEmpty) {
        // these get another number once they are backed up
        final said = await _memoryChoices();
        said['notFeatured'] = {
          ..._Memories._strings(said['notFeatured']),
          ..._Memories._strings(here.toList()),
        }.toList();
        await _writeMemories();
      }
      return DrimeServer._reply(request, const <String, Object?>{});
    }
    if (body['of'] case final List<dynamic> ids) {
      final isFeaturable = await _featurable();
      return DrimeServer._reply(request, {
        'ids': [
          for (final id in ids)
            if (_itemOf(_photoOf('$id')) case final item? when isFeaturable(item)) id,
        ],
      });
    }
    return DrimeServer._reply(request, {
      'ids': [
        for (final entry in await _pickFeatured())
          if (_itemOf(entry) case final item?) _Smart._assetId(item),
      ],
    });
  }

  /// Whether a photo may be shown without anybody asking for it. What nobody has looked at yet could be anything, unless the
  /// person likes it.
  Future<bool Function(DrimeItem item)> _featurable() async {
    _settlePhone();
    final smart = _smart;
    final out = await _unasked();
    final texts = smart?.store.texts ?? const <int, String>{};
    return (item) {
      final entry = item.entry.id;
      return !out.contains(entry) &&
          _isShown(item) &&
          !item.isVideo &&
          !'${item.folder ?? smart?.photoOf(entry)?.folder ?? ''}/${item.entry.name}'.toLowerCase().contains(
            'screenshot',
          ) &&
          !FeaturedRules.isTextHeavy(texts[entry] ?? '') &&
          (_isFavorite(item) || smart?.store.vector(entry) != null);
    };
  }

  Future<List<int>> _pickFeatured() async {
    final isFeaturable = await _featurable();
    final taken = _Memories._strings((await _memoryChoices())['notFeatured']);
    final names = taken.isEmpty ? const <String, int>{} : _named();
    final out = {..._notFeatured, for (final name in taken) ?names[name]};
    return FeaturedRules.pick([
      for (final item in _everywhere)
        if (!out.contains(item.entry.id) && isFeaturable(item))
          (id: item.entry.id, date: _taken(item), isFavorite: _isFavorite(item)),
    ], seed: DateTime.now().toIso8601String().substring(0, 10));
  }
}
