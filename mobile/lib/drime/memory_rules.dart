import 'dart:math';

import 'package:collection/collection.dart';
import 'package:immich_mobile/drime/trip_rules.dart';

/// `clock`: the time on the clock where it was taken, written as UTC. `length`: of a video, null when it is not known.
/// `ratio`: width by height.
typedef MemoryPhoto = ({
  int id,
  DateTime clock,
  bool isVideo,
  bool isFavorite,
  bool isLive,
  Duration? length,
  double? ratio,
  double? lat,
  double? lon,
  String? city,
  String? country,
});

/// Somebody with a name and a birthday, and the photos of them
typedef BirthdayPerson = ({String id, String name, DateTime birthDate, Set<int> photos});

/// What a memory is about. The names are stored and sent: add, never rename.
enum MemoryKind { onThisDay, trip, bestOf, season, town, birthday, custom }

/// `name`: of the trip, the town, the season or the person. `title`: as the person called it. `photos`: oldest first.
typedef MemorySet = ({
  String id,
  MemoryKind kind,
  int? year,
  String? name,
  String? person,
  String? title,
  DateTime date,
  List<int> photos,
  int cover,
});

/// A memory somebody made
typedef OwnMemory = ({String id, String title, List<int> photos, DateTime created});

/// What the person changed about the memories, with the photos by their number
typedef MemoryChoices = ({
  Set<String> favorites,
  Set<String> deleted,
  Map<String, String> titles,
  Set<String> lessDays,
  Set<String> lessPlaces,
  Set<String> lessPeople,
  Map<String, Set<int>> removed,
  Map<String, int> covers,
  Map<String, List<int>> added,
  List<OwnMemory> own,
});

/// Which memories there are, by the rules of the iPhone app (`MemoryEngine` in Memories.swift).
abstract final class MemoryRules {
  static const MemoryChoices noChoices = (
    favorites: {},
    deleted: {},
    titles: {},
    lessDays: {},
    lessPlaces: {},
    lessPeople: {},
    removed: {},
    covers: {},
    added: {},
    own: [],
  );

  static const least = 3;
  static const most = 50;
  static const ownMost = 60;
  static const _burst = Duration(seconds: 45);
  static const _seasons = {
    'summer': [6, 7, 8],
    'winter': [12, 1, 2],
    'spring': [3, 4, 5],
    'autumn': [9, 10, 11],
  };

  static String _two(int number) => '$number'.padLeft(2, '0');

  static String day(DateTime date) => '${date.year}-${_two(date.month)}-${_two(date.day)}';

  /// `photos`: what the app may pick from by itself. `own`: what a memory somebody made can hold as well. `now`: the clock
  /// here, written as UTC.
  static List<MemorySet> build(
    List<MemoryPhoto> photos, {
    required List<MemoryPhoto> own,
    required List<BirthdayPerson> people,
    required MemoryChoices choices,
    required DateTime now,
  }) {
    bool isWanted(MemoryPhoto photo) => choices.lessDays.isEmpty || !choices.lessDays.contains(day(photo.clock));
    final all = photos.where(isWanted).toList()..sort((a, b) => a.clock.compareTo(b.clock));
    final pictures = [
      for (final photo in all)
        if (!photo.isVideo) photo,
    ];
    final byId = {for (final photo in own.followedBy(photos).where(isWanted)) photo.id: photo};

    MemorySet? make(
      String id,
      MemoryKind kind,
      List<MemoryPhoto> list, {
      required int min,
      int max = most,
      DateTime? date,
      int? year,
      String? name,
      String? person,
    }) {
      if (list.length < min || choices.deleted.contains(id) || choices.lessPeople.contains(person)) {
        return null;
      }
      if ((kind == .trip || kind == .town) && choices.lessPlaces.contains(name)) {
        return null;
      }
      final gone = choices.removed[id] ?? const <int>{};
      final left = list.where((photo) => !gone.contains(photo.id)).toList();
      if (left.length < min) {
        return null;
      }
      final picked = curate(left, max);
      // (without bursts and screenshots there must be enough left)
      final enough = kind == .birthday ? min : (min ~/ 2 > least ? min ~/ 2 : least);
      if (picked.length < enough) {
        return null;
      }
      final there = {for (final photo in picked) photo.id};
      final shown = [
        ...picked,
        for (final added in choices.added[id] ?? const <int>[])
          if (!there.contains(added) && !gone.contains(added)) ?byId[added],
      ]..sort((a, b) => a.clock.compareTo(b.clock));
      return (
        id: id,
        kind: kind,
        year: year,
        name: name,
        person: person,
        title: choices.titles[id],
        date: date ?? picked.last.clock,
        photos: [for (final photo in shown) photo.id],
        cover: shown.any((photo) => photo.id == choices.covers[id]) ? choices.covers[id]! : cover(shown).id,
      );
    }

    final today = [
      for (final (year, list, min) in _onThisDay(all, now.month, now.day, now.year))
        ?make(_dayId(year, now.month, now.day), .onThisDay, list, min: min, date: now, year: year),
    ];

    final rest = <MemorySet?>[
      // a favorite of another day stays
      for (final id in choices.favorites)
        if (_dayOf(id) case (
          final int year,
          final int month,
          final int date,
        ) when month != now.month || date != now.day)
          for (final (found, list, min) in _onThisDay(all, month, date, now.year))
            if (found == year) make(id, .onThisDay, list, min: min, date: DateTime.utc(year, month, date), year: year),
      ..._trips(all).map(
        (trip) => make(
          'trip-${trip.photos.first.clock.millisecondsSinceEpoch ~/ 1000}',
          .trip,
          trip.photos.where((photo) => !photo.isVideo).toList(),
          min: 6,
          date: trip.photos.first.clock,
          year: trip.photos.first.clock.year,
          name: trip.title,
        ),
      ),
    ];

    final byYear = groupBy(pictures, (photo) => photo.clock.year);
    final years = byYear.keys.toList()..sort((a, b) => b - a);
    for (final year in years.take(4)) {
      if (year < now.year || now.month >= 11) {
        rest.add(make('best-$year', .bestOf, byYear[year]!, min: 30, max: 45, year: year));
      }
    }
    var seasons = 0;
    for (final year in years) {
      for (final MapEntry(key: name, value: months) in _seasons.entries) {
        final list = byYear[year]!.where((photo) => months.contains(photo.clock.month)).toList();
        if (seasons < 4 && list.length >= 20) {
          rest.add(make('season-$name-$year', .season, list, min: 20, max: 40, year: year, name: name));
          seasons++;
        }
      }
    }

    final byTown = groupBy(pictures.where((photo) => photo.city != null), (photo) => photo.city!).entries.toList();
    mergeSort(byTown, compare: (a, b) => b.value.length - a.value.length);
    for (final MapEntry(key: town, value: list) in byTown.take(6)) {
      if ({for (final photo in list) photo.clock.year}.length >= 3) {
        rest.add(make('city-$town', .town, list, min: 15, max: 45, name: town));
      }
    }

    final soon = <MemorySet>[];
    for (final person in people) {
      final list = [
        for (final photo in pictures)
          if (person.photos.contains(photo.id) &&
              _daysFrom(photo.clock, person.birthDate, photo.clock.year).abs() <= 1.5)
            photo,
      ];
      final memory = make(
        'birthday-${person.id}',
        .birthday,
        list,
        min: 4,
        max: 40,
        year: person.birthDate.year,
        name: person.name,
        person: person.id,
      );
      // (also around the turn of the year)
      final isSoon = [
        now.year - 1,
        now.year,
        now.year + 1,
      ].any((year) => _daysFrom(now, person.birthDate, year).abs() <= 3);
      if (memory != null) {
        (isSoon ? soon : rest).add(memory);
      }
    }

    final mine = <MemorySet>[];
    for (final memory in choices.own) {
      if (choices.deleted.contains(memory.id)) {
        continue;
      }
      final gone = choices.removed[memory.id] ?? const <int>{};
      final list = [
        for (final id in {...memory.photos, ...?choices.added[memory.id]})
          if (!gone.contains(id)) ?byId[id],
      ];
      final picked = best(list, ownMost);
      if (picked.length < least) {
        continue;
      }
      final chosen = choices.covers[memory.id];
      mine.add((
        id: memory.id,
        kind: .custom,
        year: null,
        name: null,
        person: null,
        title: choices.titles[memory.id] ?? memory.title,
        date: memory.created,
        photos: [for (final photo in picked) photo.id],
        cover: picked.any((photo) => photo.id == chosen) ? chosen! : cover(picked).id,
      ));
    }
    final others = rest.nonNulls.toList();
    mergeSort(others, compare: (a, b) => b.date.compareTo(a.date));
    return [...mine, ...soon, ...today, ...others];
  }

  static String _dayId(int year, int month, int day) => 'today-$year-${_two(month)}${_two(day)}';

  static (int, int, int)? _dayOf(String id) => switch (RegExp(r'^today-(\d{4})-(\d\d)(\d\d)$').firstMatch(id)) {
    final found? => (int.parse(found[1]!), int.parse(found[2]!), int.parse(found[3]!)),
    null => null,
  };

  /// Days between a time and this day of a year
  static double _daysFrom(DateTime time, DateTime date, int year) =>
      time.difference(DateTime.utc(year, date.month, date.day)).inMinutes / Duration.minutesPerDay;

  /// The earlier years that have photos of this day; if none has, those with photos of the three days before and after.
  /// With the least number of photos that make a memory.
  static List<(int, List<MemoryPhoto>, int)> _onThisDay(List<MemoryPhoto> photos, int month, int day, int thisYear) {
    final exact = groupBy(
      photos.where((photo) {
        final clock = photo.clock;
        return clock.month == month && clock.day == day && clock.year < thisYear && clock.year > 1970;
      }),
      (photo) => photo.clock.year,
    );
    final near = exact.isNotEmpty
        ? exact
        : groupBy(
            photos.where((photo) {
              final clock = photo.clock;
              final here = DateTime.utc(clock.year, clock.month, clock.day);
              return !photo.isVideo &&
                  clock.year < thisYear &&
                  clock.year > 1970 &&
                  here.difference(DateTime.utc(clock.year, month, day)).inDays.abs() <= 3;
            }),
            (photo) => photo.clock.year,
          );
    final years = near.keys.toList()..sort((a, b) => b - a);
    return [for (final year in years) (year, near[year]!, exact.isNotEmpty ? 3 : 4)];
  }

  static List<({List<MemoryPhoto> photos, String? title})> _trips(List<MemoryPhoto> photos) {
    final placed = photos.where((photo) => photo.lat != null && photo.lon != null).toList();
    final trips = [
      for (final trip in TripRules.trips([
        for (final photo in placed)
          (date: photo.clock, lat: photo.lat!, lon: photo.lon!, city: photo.city, country: photo.country),
      ]))
        (photos: [for (final i in trip.shots) placed[i]], title: trip.title),
    ];
    mergeSort(trips, compare: (a, b) => b.photos.length - a.photos.length);
    return trips.take(8).toList();
  }

  /// One of each burst, favorites always, evenly over the whole time. Of videos those of two seconds and more, and at most
  /// a fifth.
  static List<MemoryPhoto> curate(List<MemoryPhoto> list, int max) {
    final usable = [
      for (final photo in list)
        if (!_looksLikeScreenshot(photo) &&
            (!photo.isVideo || (photo.length ?? Duration.zero) >= const Duration(seconds: 2)))
          photo,
    ]..sort((a, b) => a.clock.compareTo(b.clock));
    Set<int>? videos;
    if (usable.any((photo) => !photo.isVideo)) {
      final apart = <MemoryPhoto>[];
      for (final video in usable.where((photo) => photo.isVideo)) {
        if (video.isFavorite || apart.isEmpty || video.clock.difference(apart.last.clock) >= _burst) {
          apart.add(video);
        }
      }
      final few = max < 5 ? 1 : max ~/ 5;
      if (apart.length > few) {
        videos = {for (final video in _spread(apart, few)) video.id};
      }
    }
    final kept = <MemoryPhoto>[];
    for (final photo in usable) {
      if (photo.isVideo && videos != null && !videos.contains(photo.id)) {
        continue;
      }
      if (kept.isNotEmpty && !photo.isFavorite && photo.clock.difference(kept.last.clock) < _burst) {
        continue;
      }
      kept.add(photo);
    }
    if (kept.length <= max) {
      return kept;
    }
    final favorites = kept.where((photo) => photo.isFavorite).take(max ~/ 2).toList();
    final others = kept.where((photo) => !photo.isFavorite).toList();
    if (others.isEmpty) {
      return kept.take(max).toList();
    }
    return [...favorites, ..._spread(others, max - favorites.length)]..sort((a, b) => a.clock.compareTo(b.clock));
  }

  /// The best of them, and where hardly any passes for that (screenshots, short videos) simply some
  static List<MemoryPhoto> best(List<MemoryPhoto> list, int max) {
    final picked = curate(list, max);
    return picked.length >= least ? picked : _spread(list.sorted((a, b) => a.clock.compareTo(b.clock)), max);
  }

  static List<MemoryPhoto> _spread(List<MemoryPhoto> list, int count) => list.length <= count
      ? list
      : [for (var i = 0; i < count; i++) list[min(list.length - 1, (i * list.length / count).floor())]];

  static MemoryPhoto cover(List<MemoryPhoto> photos) {
    final pictures = photos.where((photo) => !photo.isVideo).toList();
    final list = pictures.isEmpty ? photos : pictures;
    return list.firstWhereOrNull((photo) => photo.isFavorite) ?? list[list.length ~/ 3];
  }

  /// The screen of a phone is longer than any photo of its camera.
  static bool _looksLikeScreenshot(MemoryPhoto photo) {
    final ratio = photo.ratio;
    if (ratio == null || ratio <= 0 || photo.isLive) {
      return false;
    }
    final narrow = ratio < 1 ? ratio : 1 / ratio;
    return narrow >= 0.455 && narrow <= 0.470;
  }
}
