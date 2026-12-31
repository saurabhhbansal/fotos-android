part of 'drime_server.dart';

typedef _Where = ({
  DateTime at,
  Iterable<DrimeItem> items,

  /// With the number of photos, most first
  Map<String, int> cities,
  Map<String, int> countries,
  List<int> years,
  Set<({double latitude, double longitude})> spots,
  List<String> folders,

  /// Towns with photos of a winter
  Map<String, List<String>> winter,
});

/// What the search page offers while somebody types and before, and what a typed sentence means ([SearchPlan]). Hidden
/// photos and people give nothing away here.
extension _Search on DrimeServer {
  /// Typing goes on faster than photos come in.
  static const _fresh = Duration(seconds: 20);
  static const _enoughForWinter = 5;

  _Where _where() {
    final items = library.items;
    if (_places case final last? when identical(last.items, items) && DateTime.now().difference(last.at) < _fresh) {
      return last;
    }
    _smart?.settle();
    final cities = <String, int>{};
    final countries = <String, int>{};
    final years = <int>{};
    final spots = <({double latitude, double longitude})>{};
    final folders = <String>{};
    final winter = <String, List<String>>{};
    for (final item in _everywhere) {
      if (!_isOpen(item)) {
        continue;
      }
      final clock = _clock(item);
      years.add(clock.year);
      folders.addAll(item.folders);
      final place = _place(item);
      if (place == null) {
        continue;
      }
      spots.add(place);
      final name = places?.find(place.latitude, place.longitude);
      if (name?.country case final country?) {
        countries.update(country, (count) => count + 1, ifAbsent: () => 1);
      }
      if (name?.city case final city?) {
        cities.update(city, (count) => count + 1, ifAbsent: () => 1);
        if (clock.month == 12 || clock.month <= 2) {
          (winter[city] ??= []).add(_Smart._assetId(item));
        }
      }
    }
    Map<String, int> most(Map<String, int> names) => Map.fromEntries(
      names.entries.toList()..sort((a, b) => a.value != b.value ? b.value.compareTo(a.value) : a.key.compareTo(b.key)),
    );
    return _places = (
      at: DateTime.now(),
      items: items,
      cities: most(cities),
      countries: most(countries),
      years: years.toList()..sort((a, b) => b.compareTo(a)),
      spots: spots,
      folders: folders.where((folder) => folder.isNotEmpty).toList()..sort(),
      winter: winter,
    );
  }

  /// Those with a name, as they stand in the list of people
  List<KnownPerson> _withNames() {
    final smart = _smart;
    if (smart == null) {
      return const [];
    }
    final counts = <String, int>{};
    for (final face in smart.store.faces(withVectors: false)) {
      if (face.person case final person?) {
        if (smart.itemOf(face.photo) case final item? when _isOpen(item)) {
          counts.update(person, (count) => count + 1, ifAbsent: () => 1);
        }
      }
    }
    int favorite(KnownPerson person) => person.isFavorite ? 0 : 1;
    return [
      for (final person in smart.store.people())
        if (person.name.isNotEmpty && !person.isHidden && counts.containsKey(person.id)) person,
    ]..sort(
      (a, b) =>
          a.isFavorite != b.isFavorite ? favorite(a).compareTo(favorite(b)) : counts[b.id]!.compareTo(counts[a.id]!),
    );
  }

  SearchPlan _plan(String sentence) => SearchPlan(
    sentence,
    cities: _where().cities.keys,
    countries: _where().countries.keys,
    people: [for (final person in _withNames()) (person.id, person.name)],
  );

  /// What was asked for, together with what the sentence says. What was chosen wins over what was typed.
  Map<String, dynamic> _planned(Map<String, dynamic> body) {
    final sentence = '${body['query'] ?? ''}';
    if (sentence.trim().isEmpty) {
      return body;
    }
    final plan = _plan(sentence);
    final hasTime = body['takenAfter'] != null || body['takenBefore'] != null;
    // (without a zone: the clock where it was taken)
    String said(DateTime time) => time.toIso8601String().replaceAll('Z', '');
    return {
      ...body,
      'query': plan.rest,
      if (plan.people.isNotEmpty) 'personIds': {...?(body['personIds'] as List?), ...plan.people}.toList(),
      if (plan.kind case final kind?) 'kinds': [kind.name],
      if (body['city'] == null) 'city': ?plan.city,
      if (body['city'] == null && body['country'] == null) 'country': ?plan.country,
      if (!hasTime) ...{
        if (plan.from case final from?) 'takenAfter': said(from),
        if (plan.until case final until?) 'takenBefore': said(until.subtract(const Duration(milliseconds: 1))),
      },
    };
  }

  static double _km(double lat, double lon, ({double latitude, double longitude}) spot) {
    final up = spot.latitude - lat;
    var side = (spot.longitude - lon).abs();
    side = side > 180 ? 360 - side : side;
    side *= cos(lat * pi / 180);
    return 111.2 * sqrt(up * up + side * side);
  }

  /// Without words: what to begin with. With `query`: what fits it, to look for (`offers`) and to open (`found`); the
  /// words already chosen come as `words`. Albums are known to the app itself.
  Future<void> _offer(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final query = foldText('${body['query'] ?? ''}').trim();
    final chosen = [for (final word in body['words'] as List? ?? const []) foldText('$word')];
    final where = _where();
    final people = _withNames();
    final kinds = (await _kinds()).keys.where(SearchPlan.kindWords.containsKey).toList();
    Map<String, Object?> one(String type, String id, String name, [Map<String, Object?> more = const {}]) => {
      'type': type,
      'id': id,
      'name': name,
      ...more,
    };
    Map<String, Object?> person(KnownPerson person) =>
        one('person', person.id, person.name, {'updatedAt': person.changed.toIso8601String()});
    Map<String, Object?> kind(PhotoKind kind) => one('kind', kind.name, kind.name);
    Map<String, Object?> folder(String path) => one('folder', path, path.split('/').last);

    if (query.isEmpty && chosen.isEmpty) {
      return DrimeServer._reply(request, {
        'offers': [
          ...people.take(15).map(person),
          ...where.cities.keys.take(30).map((city) => one('city', city, city)),
          ...kinds.take(8).map(kind),
        ],
        'found': const <Object>[],
        'winter': switch (where.winter.entries.where((city) => city.value.length >= _enoughForWinter).toList()) {
          [] => null,
          final cities => () {
            final city = cities.reduce((a, b) => b.value.length > a.value.length ? b : a);
            return {'city': city.key, 'ids': city.value};
          }(),
        },
      });
    }

    bool begins(String name) {
      final plain = foldText(name);
      return query.isNotEmpty && (plain.startsWith(query) || plain.split(' ').any((word) => word.startsWith(query)));
    }

    bool holds(String name) {
      final plain = foldText(name);
      return query.isNotEmpty && plain.contains(query) || chosen.any(plain.contains);
    }

    final cities = (where.cities.keys.where(begins).toList()..sort()).take(3).toList();
    final countries = where.countries.keys.where(begins).take(2).toList();
    final names = {...cities, ...countries}.map(foldText).toSet();
    return DrimeServer._reply(request, {
      'offers': [
        ...people.where((person) => begins(person.name)).take(3).map(person),
        ...cities.map((city) => one('city', city, city)),
        ...countries.map((country) => one('country', country, country)),
        for (final town
            in (query.length < 3 ? const <DrimeTown>[] : places?.startingWith(query) ?? const [])
                .where(
                  (town) =>
                      names.add(foldText(town.name)) &&
                      where.spots.any((spot) => _km(town.lat, town.lon, spot) <= town.km),
                )
                .take(3))
          one('area', town.name, town.name, {'country': town.country, 'lat': town.lat, 'lon': town.lon, 'km': town.km}),
        ...where.folders.where((path) => begins(path.split('/').last)).take(3).map(folder),
        ...kinds
            .where((kind) => query.isNotEmpty && SearchPlan.kindWords[kind]!.any((word) => word.startsWith(query)))
            .take(3)
            .map(kind),
        if (RegExp(r'^\d{2,4}$').hasMatch(query))
          ...where.years
              .where((year) => '$year'.startsWith(query))
              .take(4)
              .map((year) => one('year', '$year', '$year')),
      ],
      'found': [
        ...people.where((person) => holds(person.name)).map(person),
        ...where.folders.where((path) => holds(path.split('/').last)).map(folder),
        ...kinds
            .where(
              (kind) =>
                  query.length >= 3 && SearchPlan.kindWords[kind]!.any((word) => word.contains(query)) ||
                  chosen.contains(foldText(kind.name)),
            )
            .map(kind),
      ],
    });
  }

  /// How many of the photos were found by the text on them
  Future<void> _countText(HttpRequest request) async {
    final body = await DrimeServer._body(request);
    final tags = [...?(body['tagIds'] as List?), SearchTags.onlyText];
    return DrimeServer._reply(request, {
      'count': (await _find({...body, 'tagIds': tags}, isSmart: true)).length,
    });
  }
}
