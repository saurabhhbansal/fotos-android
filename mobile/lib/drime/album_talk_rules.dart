import 'dart:math';

import 'package:immich_mobile/drime/shared_notes.dart';

/// A comment on a file, as Drime keeps it (`AlbumTalkRules.swift`, docs/devices-format.md of the iPhone app, 5). Drime has
/// no like of a file: a comment that is nothing but a thumb is one, so it shows in Drime's own app too.
class TalkComment {
  static const like = '👍';
  static const maxText = 2000;

  final int id;

  /// Drime's number of the photo or video, of who wrote it, and what to call them
  final int entry;
  final int? user;
  final String name;
  final String text;
  final DateTime? at;

  const TalkComment({
    required this.id,
    required this.entry,
    required this.user,
    required this.name,
    required this.text,
    this.at,
  });

  bool get isLike => isThumb(text);

  /// A thumb in any skin colour, and nothing else
  static bool isThumb(String raw) =>
      String.fromCharCodes(
        raw.runes.take(40).where((rune) => rune != 0xFE0F && !(rune >= 0x1F3FB && rune <= 0x1F3FF)),
      ).replaceAll(RegExp(r'\s'), '') ==
      like;

  static final _mention = RegExp(r'@\[([^\]\n]{1,80})\]\([^)\n]{0,40}\)');
  static final _odd = RegExp(
    r'[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u00ad\u200e\u200f\u202a-\u202e\u2066-\u2069\ufeff\ufffe\uffff]',
  );

  /// Text from other people: no control or direction-changing characters, at most two line breaks in a row, bounded.
  /// Drime writes a mention as `@[Name](12)`.
  static String clean(String raw) {
    final text = String.fromCharCodes(raw.runes.take(maxText * 2))
        .replaceAllMapped(_mention, (match) => '@${match[1]}')
        .replaceAll('\r\n', '\n')
        .replaceAll(_odd, '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return String.fromCharCodes(text.runes.take(maxText)).trim();
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'entry': entry,
    'user': user,
    'name': name,
    'text': text,
    'at': at?.millisecondsSinceEpoch,
  };

  factory TalkComment.fromJson(Map<String, dynamic> json) => TalkComment(
    id: json['id'] as int,
    entry: json['entry'] as int,
    user: json['user'] as int?,
    name: json['name'] as String,
    text: json['text'] as String,
    at: json['at'] == null ? null : DateTime.fromMillisecondsSinceEpoch(json['at'] as int, isUtc: true),
  );

  /// What `comments/getAll` answers about [entry]: a list, or an object of comments; answers to a comment are inside it.
  /// What can't be read is left out, so that one odd comment does not take the others with it.
  static List<TalkComment> read(Object? json, int entry) {
    final found = <int, TalkComment>{};
    void add(Object? list, int depth) {
      for (final raw in list is List ? list : (list is Map ? list.values : const <Object?>[])) {
        final id = raw is Map ? _int(raw['id']) : null;
        if (raw is! Map || id == null || id <= 0) {
          continue;
        }
        if (found.length >= 1000) {
          return;
        }
        final text = clean(_word(raw['content']));
        if (raw['archived'] != true && (_int(raw['archived']) ?? 0) == 0 && text.isNotEmpty) {
          final name = SharedText.title('${_word(raw['first_name'])} ${_word(raw['last_name'])}', '');
          found.putIfAbsent(
            id,
            () => TalkComment(
              id: id,
              entry: entry,
              user: _int(raw['user_id']),
              name: name.isEmpty ? SharedText.title(_word(raw['user_email']), '') : name,
              text: text,
              at: _date(_word(raw['created_at'])),
            ),
          );
        }
        if (depth < 3) {
          add(raw['replies'], depth + 1);
        }
      }
    }

    add(json, 0);
    return found.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  }

  static int? _int(Object? value) => value is num || value is String ? num.tryParse('$value')?.toInt() : null;
  static String _word(Object? value) => value is String ? value : '';

  /// (a time without a zone is UTC)
  static DateTime? _date(String text) =>
      DateTime.tryParse(RegExp(r'(Z|[+-]\d\d:?\d\d)$').hasMatch(text) ? text : '${text}Z')?.toUtc();
}

abstract final class TalkRules {
  static Map<int, int> newest(List<({int id, int entry})> said) {
    final all = <int, int>{};
    for (final activity in said) {
      all[activity.entry] = max(all[activity.entry] ?? 0, activity.id);
    }
    return all;
  }

  /// Photos whose comments are asked for. [said]: the photos somebody commented on, with the number of the activity
  /// (null: Drime doesn't say). [seen]: the newest activity already read. The newest few are always asked again: the
  /// list keeps comments that were deleted.
  static List<int> wanted(
    Iterable<int> photos,
    List<({int id, int entry})>? said,
    Map<int, int> seen, {
    int again = 15,
    int most = 60,
  }) {
    if (said == null) {
      return (photos.toList()..sort((a, b) => b.compareTo(a))).take(40).toList();
    }
    final there = photos.toSet();
    final last = newest(said);
    final order = last.keys.where(there.contains).toList()
      ..sort((a, b) => last[a] == last[b] ? b.compareTo(a) : last[b]!.compareTo(last[a]!));
    return [
      for (final (index, entry) in order.indexed)
        if (index < again || seen[entry] != last[entry]) entry,
    ].take(most).toList();
  }
}
