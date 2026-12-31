import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/memory_rules.dart';

void main() {
  final now = DateTime.utc(2026, 7, 15, 10);
  var next = 0;
  setUp(() => next = 0);

  MemoryPhoto photo(
    DateTime clock, {
    bool isVideo = false,
    bool isFavorite = false,
    Duration? length,
    double ratio = 0.75,
    (double, double)? at,
    String? city,
  }) => (
    id: next++,
    clock: clock,
    isVideo: isVideo,
    isFavorite: isFavorite,
    isLive: false,
    length: length,
    ratio: ratio,
    lat: at?.$1,
    lon: at?.$2,
    city: city,
    country: city == null ? null : 'India',
  );
  List<MemoryPhoto> some(int count, DateTime from, {Duration apart = const Duration(minutes: 5), String? city}) => [
    for (var i = 0; i < count; i++) photo(from.add(apart * i), city: city),
  ];
  List<MemorySet> build(
    List<MemoryPhoto> photos, {
    MemoryChoices choices = MemoryRules.noChoices,
    List<BirthdayPerson> people = const [],
    List<MemoryPhoto>? own,
    DateTime? on,
  }) => MemoryRules.build(photos, own: own ?? photos, people: people, choices: choices, now: on ?? now);
  List<String> ids(List<MemorySet> memories) => [for (final memory in memories) memory.id];
  MemoryChoices choose({
    Set<String> favorites = const {},
    Set<String> deleted = const {},
    Map<String, String> titles = const {},
    Set<String> lessDays = const {},
    Set<String> lessPlaces = const {},
    Set<String> lessPeople = const {},
    Map<String, Set<int>> removed = const {},
    Map<String, int> covers = const {},
    Map<String, List<int>> added = const {},
    List<OwnMemory> own = const [],
  }) => (
    favorites: favorites,
    deleted: deleted,
    titles: titles,
    lessDays: lessDays,
    lessPlaces: lessPlaces,
    lessPeople: lessPeople,
    removed: removed,
    covers: covers,
    added: added,
    own: own,
  );

  test('this day in earlier years: three photos, or four of the days around it', () {
    expect(build(some(2, DateTime.utc(2024, 7, 15, 9))), isEmpty);
    expect(ids(build(some(3, DateTime.utc(2024, 7, 15, 9)))), ['today-2024-0715']);
    expect(build(some(3, DateTime.utc(2024, 7, 12, 9))), isEmpty);
    expect(ids(build(some(4, DateTime.utc(2024, 7, 12, 9)))), ['today-2024-0715']);
    expect(build(some(4, DateTime.utc(2024, 7, 11, 9))), isEmpty);
    expect(build(some(4, DateTime.utc(2026, 7, 15, 9))), isEmpty, reason: 'this year');
  });

  test('of a burst one, favorites always, no screenshots, few videos', () {
    final day = DateTime.utc(2024, 7, 15, 9);
    expect(build(some(9, day, apart: const Duration(seconds: 4))), isEmpty, reason: 'one burst');
    next = 0;
    final shots = [
      ...some(3, day),
      photo(day.add(const Duration(seconds: 3)), isFavorite: true),
      photo(day.add(const Duration(hours: 1)), ratio: 0.4615),
      photo(day.add(const Duration(hours: 2)), isVideo: true, length: const Duration(seconds: 1)),
      photo(day.add(const Duration(hours: 3)), isVideo: true, length: const Duration(seconds: 9)),
    ];
    final memory = build(shots).single;
    expect(memory.photos, [0, 3, 1, 2, 6]);
    expect(memory.cover, 3);

    final many = MemoryRules.curate([
      ...some(200, day),
      for (var i = 0; i < 40; i++)
        photo(day.add(Duration(hours: 20, minutes: i)), isVideo: true, length: const Duration(seconds: 5)),
    ], 50);
    expect(many, hasLength(50));
    expect(many.where((photo) => photo.isVideo).length, lessThanOrEqualTo(10));
  });

  test('the best of a year from 30 photos on, the running year from November', () {
    // (in the seasons there are fewer than 20 each)
    List<MemoryPhoto> year(int year, int count) =>
        some(count, DateTime.utc(year, 1, 5), apart: const Duration(days: 11));
    expect(build(year(2024, 29)), isEmpty);
    expect(ids(build(year(2024, 30))), ['best-2024']);
    expect(build(year(2026, 30)), isEmpty);
    expect(ids(build(year(2026, 30), on: DateTime.utc(2026, 11, 20))), ['best-2026']);
  });

  test('a season from 20 photos on, four at most', () {
    expect(build(some(19, DateTime.utc(2024, 6, 1))), isEmpty);
    expect(ids(build(some(20, DateTime.utc(2024, 6, 1)))), ['season-summer-2024']);
    expect(ids(build([for (var year = 2021; year < 2027; year++) ...some(20, DateTime.utc(year, 4, 2))])), [
      'season-spring-2026',
      'season-spring-2025',
      'season-spring-2024',
      'season-spring-2023',
    ]);
  });

  test('a town of three years from 15 photos on', () {
    List<MemoryPhoto> town(int last) => [
      ...some(7, DateTime.utc(2021, 3, 1), city: 'Agra'),
      ...some(7, DateTime.utc(2022, 3, 1), city: 'Agra'),
      ...some(last, DateTime.utc(2023, 3, 1), city: 'Agra'),
    ];
    expect(build(town(0)), isEmpty);
    expect(ids(build(town(1))), ['city-Agra']);
    expect(build(town(1), choices: choose(lessPlaces: {'Agra'})), isEmpty);
    expect(build(some(18, DateTime.utc(2021, 3, 1), city: 'Agra')), isEmpty, reason: 'one year');
  });

  test('a trip from six photos on', () {
    final home = [
      for (var day = 0; day < 300; day += 7)
        photo(DateTime.utc(2023, 1, 1 + day, 8), at: (30.7333, 76.7794), city: 'Chandigarh'),
    ];
    List<String> trips(int count, {MemoryChoices choices = MemoryRules.noChoices}) => [
      for (final memory in build([
        ...home,
        for (var i = 0; i < count; i++) photo(DateTime.utc(2023, 3, 1, 9, i), at: (31.6340, 74.8723), city: 'Amritsar'),
      ], choices: choices))
        if (memory.kind == .trip) '${memory.name} ${memory.year}',
    ];
    expect(trips(5), isEmpty);
    expect(trips(6), ['Amritsar 2023']);
    expect(trips(6, choices: choose(lessPlaces: {'Amritsar'})), isEmpty);
  });

  test('birthdays: four photos within a day and a half, first when the day is near', () {
    List<MemorySet> birthday(int count, {DateTime? on, MemoryChoices choices = MemoryRules.noChoices}) {
      next = 0;
      final photos = [...some(count, DateTime.utc(2024, 5, 21, 1)), ...some(3, DateTime.utc(2022, 7, 15, 9))];
      return build(
        photos,
        people: [
          (id: 'anna', name: 'Anna', birthDate: DateTime.utc(1990, 5, 20), photos: {for (var i = 0; i < 20; i++) i}),
        ],
        on: on,
        choices: choices,
      );
    }

    expect(ids(birthday(3)), ['today-2022-0715']);
    expect(ids(birthday(4)), ['today-2022-0715', 'birthday-anna']);
    expect(birthday(4).last.name, 'Anna');
    expect(ids(birthday(4, choices: choose(lessPeople: {'anna'}))), ['today-2022-0715']);
    expect(ids(birthday(4, on: DateTime.utc(2026, 5, 18))).first, 'birthday-anna');
  });

  test('today first, then by date', () {
    expect(
      ids(
        build([
          ...some(20, DateTime.utc(2023, 1, 2)),
          ...some(20, DateTime.utc(2024, 4, 2)),
          ...some(3, DateTime.utc(2020, 7, 15)),
        ]),
      ),
      ['today-2020-0715', 'season-spring-2024', 'season-winter-2023'],
    );
  });

  test('what the person changed', () {
    final photos = some(5, DateTime.utc(2024, 7, 15, 9));
    const id = 'today-2024-0715';
    expect(build(photos, choices: choose(deleted: {id})), isEmpty);
    expect(build(photos, choices: choose(lessDays: {'2024-07-15'})), isEmpty);
    final changed = build(
      photos,
      choices: choose(
        titles: {id: 'Beach'},
        removed: {
          id: {0},
        },
        covers: {id: 4},
      ),
    ).single;
    expect(
      [changed.title, changed.photos, changed.cover],
      [
        'Beach',
        [1, 2, 3, 4],
        4,
      ],
    );
    expect(
      build(
        photos,
        choices: choose(
          removed: {
            id: {0, 1, 2},
          },
        ),
      ),
      isEmpty,
      reason: 'two are left',
    );
    // a favorite stays on other days
    expect(
      ids(
        build(
          photos,
          on: DateTime.utc(2026, 9, 1),
          choices: choose(favorites: {id}),
        ),
      ),
      [id],
    );
    expect(build(photos, on: DateTime.utc(2026, 9, 1)), isEmpty);
  });

  test('a memory somebody made comes first and may hold anything that is still there', () {
    final photos = some(3, DateTime.utc(2024, 7, 15, 9));
    final papers = [for (var i = 0; i < 3; i++) photo(DateTime.utc(2024, 2, 1, i), ratio: 0.4615)];
    final own = (
      id: 'custom-1',
      title: 'Party',
      photos: [for (final paper in papers) paper.id, 99],
      created: DateTime.utc(2025),
    );
    final memories = build(
      photos,
      own: [...photos, ...papers],
      choices: choose(own: [own]),
    );
    expect(ids(memories), ['custom-1', 'today-2024-0715']);
    expect(memories.first.title, 'Party');
    expect(memories.first.photos, [3, 4, 5]);
    expect(
      ids(
        build(
          photos,
          own: [...photos, ...papers.take(2)],
          choices: choose(own: [own]),
        ),
      ),
      ['today-2024-0715'],
    );
  });
}
