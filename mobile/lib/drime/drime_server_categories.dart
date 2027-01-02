part of 'drime_server.dart';

/// The photos of "Media Types" and "Utilities" (see [CategoryRules])
extension _Categories on DrimeServer {
  static const _most = 300;
  static const _saved = Duration(days: 30);

  /// The page asks for the kinds and then for the photos of one: not worked out twice.
  static const _fresh = Duration(seconds: 20);

  File get _recentFile => File('${directory.path}/recent.json');

  /// Without anything: the kinds that have photos, with their number. With `kind`: its photos. With `viewed` or `shared`:
  /// the person looked at these photos or sent them to somebody; only this phone knows. With `clear`: forgets which.
  Future<void> _categories(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    for (final kind in [PhotoKind.recentlyViewed, PhotoKind.recentlyShared]) {
      if (body[kind == .recentlyViewed ? 'viewed' : 'shared'] case final List<dynamic> ids) {
        await _remember(kind, ids.whereType<String>());
        return DrimeServer._reply(request, const <String, Object?>{});
      }
    }
    if (body['clear'] case final String name) {
      (await _recent())[PhotoKind.values.byName(name)] = [];
      _sorted = null;
      await _writeRecent();
      return DrimeServer._reply(request, const <String, Object?>{});
    }
    final found = await _kinds();
    if (body['kind'] case final String name) {
      return DrimeServer._reply(request, {
        'ids': [
          for (final entry in found[PhotoKind.values.asNameMap()[name]] ?? const <int>[])
            ?switch (_itemOf(entry)) {
              null => null,
              final item => _Smart._assetId(item),
            },
        ],
      });
    }
    return DrimeServer._reply(request, {
      'kinds': {for (final MapEntry(key: kind, value: photos) in found.entries) kind.name: photos.length},
    });
  }

  Future<Map<PhotoKind, List<int>>> _kinds() async {
    final items = library.items;
    if (_sorted case final last? when identical(last.items, items) && DateTime.now().difference(last.at) < _fresh) {
      return last.found;
    }
    final found = await _sort(items);
    _sorted = (at: DateTime.now(), items: items, found: found);
    return found;
  }

  Set<PhotoKind> _ofText(int entry, String text) {
    if (_said[entry] case (final before, final kinds) when before == text) {
      return kinds;
    }
    final kinds = CategoryRules.ofText(text);
    _said[entry] = (text, kinds);
    return kinds;
  }

  /// The kinds of [items], of those that [where] names: else those that All Photos shows
  Future<Map<PhotoKind, List<int>>> _sort(Iterable<DrimeItem> items, {bool Function(DrimeItem item)? where}) async {
    final smart = _smart;
    final texts = smart?.store.texts ?? const <int, String>{};
    final codes = smart?.store.codes ?? const <int, bool>{};
    final looks = smart == null ? const <int, PhotoKind>{} : await _looks(smart);
    final since = DateTime.now().subtract(_saved);
    final shown = {
      for (final item in items)
        if ((where ?? _isShown)(item)) item.entry.id: item,
    };
    final found = <PhotoKind, List<int>>{};
    void add(PhotoKind kind, int entry) => (found[kind] ??= []).add(entry);
    shown.forEach((entry, item) {
      final (read, here) = (details.of(item.entry), smart?.photoOf(entry));
      final kinds = CategoryRules.ofFile((
        name: item.entry.name,
        folder: item.folder ?? here?.folder,
        isVideo: item.isVideo,
        isLive: item.motionId != null || (here?.isLive ?? false),
        width: read?.width ?? here?.width,
        height: read?.height ?? here?.height,
        make: read?.make ?? here?.camera?.make,
        model: read?.model ?? here?.camera?.model,
        lens: read?.lens ?? here?.camera?.lens,
        codec: read?.codec ?? here?.camera?.codec,
        isSpatial: read?.isSpatial ?? here?.camera?.isSpatial ?? false,
        // (one that could not be made sense of has no size)
        isRead: read?.width != null || here?.camera != null,
      ));
      if (!item.isVideo) {
        if (texts[entry] case final text?) {
          kinds.addAll(_ofText(entry, text));
        }
        if (codes[entry] ?? false) {
          kinds.add(.qrCodes);
        }
        // (one that was read counts, not one that only looks like it)
        if (looks[entry] case final kind?
            when !(kind == .qrCodes && codes.containsKey(entry)) && !kinds.contains(PhotoKind.screenshots)) {
          // the words on it say more than what it looks like
          if (kind != .documents || !kinds.contains(PhotoKind.receipts)) {
            kinds.add(kind);
          }
        }
      }
      if (_editOf(item.entry) != null) {
        kinds.add(.recentlyEdited);
      }
      if (item.entry.createdAt case final saved? when saved.isAfter(since)) {
        kinds.add(.recentlySaved);
      }
      for (final kind in kinds) {
        add(kind, entry);
      }
    });
    // (one that was only on the phone may be in Drime by now)
    final names = _named();
    final here = {for (final item in smart?.phoneItems ?? const <DrimeItem>[]) item.entry.id};
    (await _recent()).forEach((kind, photos) {
      final entries = photos.map((name) => names[name]).nonNulls.toSet();
      for (final entry in entries.where((entry) => shown.containsKey(entry) || here.contains(entry))) {
        add(kind, entry);
      }
    });
    return {for (final kind in PhotoKind.values) kind: ?found[kind]};
  }

  Future<Map<int, PhotoKind>> _looks(SmartIndex smart) async {
    Future<Map<int, double>> like(String sentence) async => switch (await _sentence(sentence)) {
      final wanted? => smart.store.like(wanted, minimum: CategoryRules.least, window: 2),
      null => const {},
    };
    final kinds = {
      for (final MapEntry(key: kind, value: sentence) in CategoryRules.looks.entries) kind: await like(sentence),
    };
    return CategoryRules.byLook(kinds, [for (final sentence in CategoryRules.others) await like(sentence)]);
  }

  // Looked at and shared, the latest first

  Future<Map<PhotoKind, List<String>>> _recent() async {
    if (_recently case final known?) {
      return known;
    }
    final read = <PhotoKind, List<String>>{};
    try {
      final json = jsonDecode(await _recentFile.readAsString()) as Map<String, dynamic>;
      for (final kind in [PhotoKind.recentlyViewed, PhotoKind.recentlyShared]) {
        read[kind] = [
          for (final photo in json[kind.name] as List? ?? const [])
            // (numbers of earlier versions)
            photo is int ? DrimeServer.assetId(photo) : photo as String,
        ];
      }
    } catch (_) {
      // there is none yet
    }
    return _recently ??= read;
  }

  Future<void> _remember(PhotoKind kind, Iterable<String> names) async {
    final recent = await _recent();
    _sorted = null;
    recent[kind] = {...names, ...?recent[kind]}.take(_most).toList();
    // paging through many photos writes once
    _writingRecent ??= Timer(const Duration(seconds: 2), () => unawaited(_writeRecent()));
  }

  Future<void> _writeRecent() async {
    _writingRecent?.cancel();
    _writingRecent = null;
    final recent = _recently;
    if (recent == null) {
      return;
    }
    try {
      final partial = File('${_recentFile.path}.new');
      await partial.writeAsString(
        jsonEncode({for (final MapEntry(key: kind, value: photos) in recent.entries) kind.name: photos}),
        flush: true,
      );
      await partial.rename(_recentFile.path);
    } on FileSystemException {
      // with the next one
    }
  }

  /// The next person to sign in on this phone does not get to see it.
  Future<void> _forgetRecent() async {
    _writingRecent?.cancel();
    _writingRecent = null;
    _recently = {};
    _said.clear();
    _sorted = null;
    if (_recentFile.existsSync()) {
      await _recentFile.delete();
    }
  }
}
