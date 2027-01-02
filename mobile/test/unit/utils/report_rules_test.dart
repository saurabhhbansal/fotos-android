import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/utils/report_rules.dart';

void main() {
  group('ReportRequest', () {
    test('has the names the website reads', () {
      final json = ReportRequest(
        kind: ReportKind.crash,
        app: '1.0 (3)',
        title: 'crashed',
        note: '  I tapped Share\n',
        reply: ' a@example.org ',
        report: '== Log',
      ).toJson();

      expect(json, {
        'v': 1,
        'platform': 'android',
        'kind': 'crash',
        'app': '1.0 (3)',
        'title': 'crashed',
        'note': 'I tapped Share',
        'reply': 'a@example.org',
        'report': '== Log',
      });
    });

    test('cuts what is too long, between characters', () {
      final long = 'ä👍' * 3000;
      final note = ReportRequest(kind: ReportKind.problem, app: 'x', title: '', note: long, reply: '', report: '').note;

      expect(note.length, inInclusiveRange(3998, 4000));
      expect(long.startsWith(note), isTrue);
      expect(note.runes.last, anyOf('ä'.runes.single, '👍'.runes.single));
    });
  });

  test('the subject of a problem is its first line', () {
    expect(ReportRules.titleOf('\n Albums are empty \nsince today'), 'Albums are empty');
    expect(ReportRules.titleOf('x' * 100).length, 60);
  });

  group('ReportRules.asks', () {
    final now = DateTime(2027, 1, 2, 12);
    bool asks(int crashedHoursAgo, int? askedHoursAgo) => ReportRules.asks(
      crashed: now.subtract(Duration(hours: crashedHoursAgo)),
      asked: askedHoursAgo == null ? null : now.subtract(Duration(hours: askedHoursAgo)),
      now: now,
    );

    test('about a new crash, once a day', () {
      expect(asks(0, null), isTrue);
      expect(asks(0, 1), isFalse);
      expect(asks(0, 30), isTrue);
    });

    test('not about an old one, or one from before the last question', () {
      expect(asks(100, null), isFalse);
      expect(asks(31, 30), isFalse);
    });
  });
}
