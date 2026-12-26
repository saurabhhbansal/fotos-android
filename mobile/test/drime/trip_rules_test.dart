import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/trip_rules.dart';

/// The same cases as in the iPhone app's `scripts/check-trips.swift`
void main() {
  List<TripShot> at(int day, double lat, double lon, String city, {String country = 'India', int count = 1}) => [
    for (var i = 0; i < count; i++)
      (
        date: DateTime.fromMillisecondsSinceEpoch(1000 * (1700000000 + day * 86400 + i * 60), isUtc: true),
        lat: lat,
        lon: lon,
        city: city,
        country: country,
      ),
  ];
  List<String?> titles(List<TripShot> shots) => TripRules.trips(shots).map((trip) => trip.title).toList();
  List<TripShot> amritsar(int day, int count) => at(day, 31.6340, 74.8723, 'Amritsar', count: count);

  // home is Chandigarh with Panchkula (Haryana) and Mohali (Punjab)
  final home = [
    for (var day = 0; day < 700; day += 7) ...[
      ...at(day, 30.7333, 76.7794, 'Chandigarh'),
      ...at(day + 1, 30.6942, 76.8606, 'Panchkula', count: 3),
      ...at(day + 2, 30.7046, 76.7179, 'Mohali', count: 3),
    ],
  ];

  test('the towns around home are home', () {
    expect(TripRules.homes(home), hasLength(1));
    expect(titles(home), isEmpty);
    expect(titles([...home, ...at(31, 30.3782, 76.7767, 'Ambala', count: 4)]), isEmpty);
  });

  test('another town of the same country is a trip', () {
    expect(titles([...home, ...amritsar(31, 5)]), ['Amritsar']);
    expect(titles([...home, ...amritsar(31, 5000)]), ['Amritsar'], reason: 'however many photos it has');
    expect(titles([...home, ...at(31, 31.1048, 77.1734, 'Shimla', count: 4)]), ['Shimla']);
    expect(titles([...home, ...amritsar(31, 2)]), isEmpty, reason: 'two photos are no trip');
  });

  test('home in between makes two trips, two towns in a row one', () {
    expect(titles([...home, ...amritsar(31, 3), ...amritsar(38, 3)]), hasLength(2));
    expect(titles([...home, ...amritsar(31, 3), ...at(32, 32.2190, 76.3234, 'Dharamsala', count: 4)]), ['Dharamsala']);
  });

  test('abroad the countries, newest first', () {
    expect(
      titles([
        ...home,
        ...at(31, 41.8902, 12.4922, 'Rome', country: 'Italy', count: 3),
        ...at(32, 48.8566, 2.3522, 'Paris', country: 'France', count: 3),
      ]),
      ['France', 'Italy'],
    );
  });

  test('a place visited every month is a second home, one visited once a year is not', () {
    final delhi = [
      for (var month = 0; month < 23; month++)
        for (var day = 4; day <= 6; day++) ...at(month * 30 + day, 28.65, 77.23, 'Delhi', count: 5),
    ];
    expect(TripRules.homes([...home, ...delhi]), hasLength(2));
    expect(titles([...home, ...delhi]), isEmpty);
    expect(
      titles([
        ...home,
        ...at(4, 28.65, 77.23, 'Delhi', count: 5),
        ...at(368, 28.65, 77.23, 'Delhi', count: 5),
      ]),
      hasLength(2),
    );
  });

  test('a small library, and an empty one', () {
    final munich = [
      for (final day in [0, 1, 2, 19]) ...at(day, 48.1374, 11.5755, 'Munich', country: 'Germany'),
    ];
    expect(titles([...munich, ...at(9, 41.8902, 12.4922, 'Rome', country: 'Italy', count: 3)]), ['Italy']);
    expect(titles([]), isEmpty);
  });

  test('80 000 photos all over the world are no problem', () {
    final many = [
      ...home,
      for (var i = 0; i < 80000; i++) ...at(i ~/ 40, 10 + (i * 7 % 5000) / 100, (i * 13 % 9000) / 100, 'Town ${i % 900}'),
    ];
    final watch = Stopwatch()..start();
    TripRules.trips(many);
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    printOnFailure('${watch.elapsedMilliseconds} ms');
  });
}
