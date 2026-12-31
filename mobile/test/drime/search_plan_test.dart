import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/smart/search_plan.dart';

void main() {
  SearchPlan plan(String sentence) => SearchPlan(
    sentence,
    cities: ['Berlin', 'Boll', 'Bad Boll', 'Goa', 'München'],
    countries: ['India', 'Germany'],
    people: [('a', 'Anna'), ('m', 'Max'), ('b', 'Anna Bell')],
  );

  test('a name and a thing', () {
    final found = plan("Anna's dog at the beach");
    expect(found.people, ['a']);
    expect(found.rest, 'dog at the beach');
    expect(SearchPlan.words(found.rest), ['dog', 'beach']);
    expect(plan('anna and max').people, ['a', 'm']);
  });

  test('a place and a time', () {
    final berlin = plan('Berlin 2024');
    expect(
      (berlin.city, berlin.from, berlin.until, berlin.rest),
      ('Berlin', DateTime.utc(2024), DateTime.utc(2025), ''),
    );
    final march = plan('munchen, march 2024');
    expect((march.city, march.from, march.until), ('München', DateTime.utc(2024, 3), DateTime.utc(2024, 4)));
    expect(plan('Dezember 2023').until, DateTime.utc(2024));
    expect(plan('dinner in india').country, 'India');
    // a town of a country says it all
    expect((plan('goa india').city, plan('goa india').country, plan('goa india').rest), ('Goa', null, 'india'));
    expect(plan('bad boll').city, 'Bad Boll');
  });

  test('kinds of photos', () {
    expect((plan('Screenshots').kind, plan('screenshots').rest), (PhotoKind.screenshots, ''));
    expect((plan('invoice amazon').kind, plan('invoice amazon').rest), (PhotoKind.receipts, 'amazon'));
    expect(plan('qr code').kind, PhotoKind.qrCodes);
    expect(plan('live photo of max').kind, PhotoKind.livePhotos);
  });

  test('only whole words, and no number that is no year', () {
    for (final (text, rest) in [
      ('goat', 'goat'),
      ('maximum', 'maximum'),
      ('IMG_2024.jpg', 'IMG_2024.jpg'),
      ('12.03.2024', '12.03.2024'),
      ('may be', 'may be'),
      ('1500 steps', '1500 steps'),
      ('videographer', 'videographer'),
    ]) {
      final found = plan(text);
      expect((found.rest, found.kind, found.city, found.from), (rest, null, null, null), reason: text);
      expect(found.people, isEmpty);
    }
  });

  test('words that say nothing are left out, unless there are only such', () {
    expect(SearchPlan.words('The photos of my Café'), ['cafe']);
    expect(SearchPlan.words('the'), ['the']);
  });
}
