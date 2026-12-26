import 'dart:math';

/// A photo that knows where it was taken
typedef TripShot = ({DateTime date, double lat, double lon, String? city, String? country});

/// What counts as a trip, by the rules of the iPhone app: photos away from home, abroad or not. Home is where photos are
/// taken on the most days, not where most photos are from: one wedding far away has more photos than a month at home.
/// The towns around it are home as well, whatever state they are in; another town of the same state may be a trip.
abstract final class TripRules {
  /// Everything this near to home is home (km)
  static const around = 40.0;

  /// A second home (family, work, a former one): photos in this many different months, on this share of the days of the first
  static const months = 6;
  static const share = 0.2;

  /// A longer break ends a trip
  static const pause = Duration(days: 4);
  static const least = 3;

  static double km((double, double) a, (double, double) b) {
    var across = (a.$2 - b.$2).abs();
    if (across > 180) {
      across = 360 - across;
    }
    final x = across * cos((a.$1 + b.$1) / 2 * pi / 180);
    final y = a.$1 - b.$1;
    return 111.2 * sqrt(x * x + y * y);
  }

  static int _day(DateTime date) => (date.millisecondsSinceEpoch / Duration.millisecondsPerDay).floor();

  /// The middle of every home (latitude, longitude), the one with the most days first
  static List<(double, double)> homes(List<TripShot> shots) {
    // squares of a quarter of a degree, at most 28 km wide
    final squares = <(int, int), _Area>{};
    for (final shot in shots) {
      (squares[((shot.lat * 4).floor(), (shot.lon * 4).floor())] ??= _Area()).add(shot);
    }
    // from south to north, so that only a narrow band has to be looked at for what is near
    final all = squares.values.toList()
      ..sort((a, b) => a.at.$1 != b.at.$1 ? a.at.$1.compareTo(b.at.$1) : a.at.$2.compareTo(b.at.$2));
    final near = [
      for (var i = 0; i < all.length; i++) [i],
    ];
    var south = 0;
    for (var i = 0; i < all.length; i++) {
      while (all[i].at.$1 - all[south].at.$1 > around / 111) {
        south++;
      }
      for (var j = south; j < i; j++) {
        if (km(all[i].at, all[j].at) <= around) {
          near[i].add(j);
          near[j].add(i);
        }
      }
    }

    final gone = <int>{};
    final homes = <(double, double)>[];
    var most = 0;
    while (gone.length < all.length) {
      var best = const <int>{};
      int? area;
      for (var i = 0; i < all.length; i++) {
        if (gone.contains(i)) {
          continue;
        }
        final close = near[i].where((other) => !gone.contains(other));
        // the days together are never more than their sum: most areas need no closer look
        if (area != null && close.fold(0, (sum, other) => sum + all[other].days.length) < best.length) {
          continue;
        }
        final days = {for (final other in close) ...all[other].days};
        // among squares that see the same days, the one with the most of its own is the middle
        if (area == null ||
            days.length > best.length ||
            days.length == best.length && all[i].days.length > all[area].days.length) {
          best = days;
          area = i;
        }
      }
      if (area == null) {
        break;
      }
      if (homes.isEmpty) {
        most = best.length;
      } else if (best.length < share * most || {for (final day in best) day * 100 ~/ 3044}.length < months) {
        break; // (months of 30.44 days)
      }
      homes.add(all[area].at);
      gone.addAll(near[area]);
    }
    return homes;
  }

  static String? _top(Iterable<String?> names) {
    final counts = <String, int>{};
    for (final name in names.nonNulls) {
      counts[name] = (counts[name] ?? 0) + 1;
    }
    String? top;
    for (final MapEntry(key: name, value: count) in counts.entries) {
      if (top == null || count > counts[top]! || count == counts[top]! && name.compareTo(top) < 0) {
        top = name;
      }
    }
    return top;
  }

  /// Newest first; `shots` are places in the list given, oldest first. The title is the town in the home country and the
  /// country abroad; null if neither is known.
  static List<({List<int> shots, String? title})> trips(List<TripShot> shots) {
    final homes = TripRules.homes(shots);
    if (homes.isEmpty) {
      return const [];
    }
    final homeCountry = _top([
      for (final shot in shots)
        if (km(homes.first, (shot.lat, shot.lon)) <= around) shot.country,
    ]);
    final order = [for (var i = 0; i < shots.length; i++) i]
      ..sort((a, b) {
        final dates = shots[a].date.compareTo(shots[b].date);
        return dates != 0 ? dates : a - b;
      });

    final found = <({List<int> shots, String? title})>[];
    var current = <int>[];
    String? country;
    void flush() {
      if (current.length >= least) {
        final isAbroad = country != null && country != homeCountry;
        found.add((shots: current, title: (isAbroad ? country : _top(current.map((i) => shots[i].city))) ?? country));
      }
      current = [];
      country = null;
    }

    for (final i in order) {
      final shot = shots[i];
      if (homes.any((home) => km(home, (shot.lat, shot.lon)) <= around)) {
        flush();
        continue;
      }
      if (current.isNotEmpty && shot.date.difference(shots[current.last].date) > pause) {
        flush();
      }
      // out at sea there is no country: still the same trip
      if (shot.country != null && country != null && shot.country != country) {
        flush();
      }
      current.add(i);
      country = shot.country ?? country;
    }
    flush();
    return found.reversed.toList();
  }
}

class _Area {
  double _lat = 0;
  double _lon = 0;
  int _count = 0;
  final days = <int>{};

  void add(TripShot shot) {
    _lat += shot.lat;
    _lon += shot.lon;
    _count++;
    days.add(TripRules._day(shot.date));
  }

  late final (double, double) at = (_lat / _count, _lon / _count);
}
