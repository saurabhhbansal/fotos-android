import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/album_talk_rules.dart';

/// The same cases as `check-album-talk.swift` of the iPhone app
void main() {
  test('a like is a thumb and nothing else', () {
    for (final text in ['👍', '👍🏽', ' 👍\n', '👍\u{FE0F}']) {
      expect(TalkComment.isThumb(text), true, reason: text);
    }
    for (final text in ['', '👍👍', '👍 nice', '👎', 'like', '❤️']) {
      expect(TalkComment.isThumb(text), false, reason: text);
    }
  });

  test('text of other people is made safe', () {
    expect(TalkComment.clean('Hi @[Anna M](12), look'), 'Hi @Anna M, look');
    expect(TalkComment.clean('a\u202Eb\u0007c'), 'abc');
    expect(TalkComment.clean('👨‍👩‍👧'), '👨‍👩‍👧');
    expect(TalkComment.clean('a\r\n\n\n\n\nb\n'), 'a\n\nb');
    expect(TalkComment.clean('x' * 100000), hasLength(TalkComment.maxText));
  });

  test('what Drime answers', () {
    final one = {
      'id': 5,
      'file_id': '9',
      'user_id': 7,
      'content': 'Hello',
      'created_at': '2026-12-31T00:10:00.000000Z',
      'first_name': 'Anna',
      'last_name': 'M',
      'archived': 0,
      'replies': [
        {'id': 6, 'file_id': 9, 'user_id': 8, 'content': 'Yes', 'user_email': 'b@example.com'},
      ],
    };
    final list = TalkComment.read([
      one,
      {'id': 'x'},
      {'id': 4, 'content': '👍', 'archived': 0},
      {'id': 3, 'content': 'old', 'archived': 1},
    ], 9);
    expect([for (final comment in list) (comment.id, comment.name)], [(4, ''), (5, 'Anna M'), (6, 'b@example.com')]);
    expect(list[1].at, DateTime.utc(2026, 12, 31, 0, 10));
    expect(TalkComment.read({'0': one}, 9), hasLength(2));
    expect(TalkComment.read('odd', 9), isEmpty);
  });

  test('what is asked for again', () {
    const acts = [(id: 50, entry: 3), (id: 40, entry: 2), (id: 30, entry: 3), (id: 20, entry: 1), (id: 10, entry: 99)];
    expect(TalkRules.wanted([1, 2, 3], acts, {}), [3, 2, 1]);
    expect(TalkRules.wanted([1, 2, 3], acts, {3: 50, 2: 40, 1: 20}, again: 1), [3]);
    expect(TalkRules.wanted([1, 2, 3], acts, {3: 50, 2: 40, 1: 19}, again: 1), [3, 1]);
    expect(TalkRules.wanted([1, 2, 3], acts, {}, most: 2), [3, 2]);
    expect(TalkRules.wanted([for (var i = 1; i <= 100; i++) i], null, {}), hasLength(40));
  });
}
