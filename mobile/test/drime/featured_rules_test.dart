import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/featured_rules.dart';

void main() {
  FeaturedPhoto photo(int id, {int? second, bool isFavorite = false}) =>
      (id: id, date: DateTime(2026).add(Duration(seconds: second ?? id * 100)), isFavorite: isFavorite);

  test('another set each day, the same one all day', () {
    final photos = [for (var i = 0; i < 1000; i++) photo(i)];
    final monday = FeaturedRules.pick(photos, seed: '1');
    expect(monday, hasLength(200));
    expect(monday.toSet(), hasLength(200));
    expect(FeaturedRules.pick(photos.reversed, seed: '1'), monday);
    final tuesday = FeaturedRules.pick(photos, seed: '2').toSet();
    expect(tuesday.intersection(monday.toSet()).length, inInclusiveRange(15, 70), reason: 'about a fifth by chance');
    // spread over the whole library
    expect(monday.where((id) => id < 500).length, inInclusiveRange(70, 130));
    // one more photo changes at most one
    final more = FeaturedRules.pick([...photos, photo(5000)], seed: '1').toSet();
    expect(monday.toSet().difference(more).length, lessThan(2));
  });

  test('favourites get up to half of the places, more if there is little else', () {
    List<int> pick(int others) => FeaturedRules.pick(
      [for (var i = 0; i < 50; i++) photo(i, isFavorite: true), for (var i = 50; i < 50 + others; i++) photo(i)],
      seed: '',
      max: 20,
    );
    expect(pick(500).where((id) => id < 50), hasLength(10));
    expect(pick(5).where((id) => id < 50), hasLength(15));
  });

  test('one of a burst, unless there is little else', () {
    final burst = [for (var i = 0; i < 20; i++) photo(i, second: i)];
    expect(FeaturedRules.pick([...burst, for (var i = 20; i < 100; i++) photo(i)], seed: ''), hasLength(81));
    expect(FeaturedRules.pick(burst, seed: ''), hasLength(20));
  });
}
