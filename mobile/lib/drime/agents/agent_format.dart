import 'dart:convert';

import 'package:crypto/crypto.dart';

/// What the app and the server for AI assistants exchange through Drime, and what the app remembers about it. The contract
/// is `docs/mcp-format.md` of the iPhone app (https://github.com/saurabhhbansal/fotos), whose server is used here too.
abstract final class AgentFormat {
  static const version = 1;
  static const index = 'agent-index-v1';
  static const results = 'agent-results-v1';
  static const changesFolder = 'agent-changes';
  static const picturesFolder = 'agent-pictures';

  static const maxChangeBytes = 1000000;
  static const maxOps = 50;
  static const maxItems = 2000;
  static const maxName = 200;
  static const maxCaption = 2000;
  static const maxText = 1000;
  static const itemsPerShard = 1500;
}

abstract final class AgentText {
  static final _id = RegExp(r'^[A-Za-z0-9._#-]{1,80}$');
  static final _changeId = RegExp(r'^chg_[A-Za-z0-9_-]{16,64}$');
  static final _odd = RegExp(r'[\p{Cc}\p{Cf}\p{Co}\p{Cs}\p{Zl}\p{Zp}]', unicode: true);

  static bool isId(String? text) => text != null && _id.hasMatch(text);

  /// The library's ID for a person an assistant made under [id]
  static String madePerson(String id) => 'person-${_uuid(id)}';

  /// The ID of the album an assistant asked for under [id]: asked for again, it is the same album
  static String madeAlbum(String id) => _uuid('album $id');

  static String _uuid(String seed) {
    final hex = sha256.convert(utf8.encode(seed)).toString();
    return [
      hex.substring(0, 8),
      hex.substring(8, 12),
      '4${hex.substring(12, 15)}',
      'a${hex.substring(15, 18)}',
      hex.substring(18, 30),
    ].join('-');
  }

  static bool isChangeId(String? text) => text != null && _changeId.hasMatch(text);

  /// One line without control or direction characters, for words of an assistant that the app shows
  static String line(String text, int length) {
    // what joins emoji stays
    final clean = text.replaceAllMapped(_odd, (match) => match[0] == '\u200D' ? '\u200D' : ' ');
    final one = clean.trim().split(RegExp(r'\s+')).join(' ');
    return one.runes.length > length ? '${String.fromCharCodes(one.runes.take(length))}…' : one;
  }

  static String name(String text) => line(text, AgentFormat.maxName);

  /// The beginning of a text; never half a character
  static String start(String text, int length) =>
      text.length <= length ? text : String.fromCharCodes(text.runes.take(length));

  /// "2026-07-15T15:30:00+02:00"
  static String time(DateTime time, [Duration offset = Duration.zero]) {
    final there = time.toUtc().add(offset).toIso8601String().split('.').first.replaceFirst('Z', '');
    if (offset == Duration.zero) {
      return '${there}Z';
    }
    String two(int number) => '$number'.padLeft(2, '0');
    final minutes = offset.inMinutes.abs();
    return '$there${offset.isNegative ? '-' : '+'}${two(minutes ~/ 60)}:${two(minutes % 60)}';
  }
}

/// One change. Which fields count depends on [op]; `was` is the value the assistant saw.
class AgentOp {
  /// IDs of people an assistant makes begin like this.
  static const newPerson = 'person-ai-';
  static const requests = {'delete_items', 'free_up', 'delete_album'};

  final Map<String, dynamic> json;

  const AgentOp(this.json);

  /// null: it could not be read
  static AgentOp? read(Object? json) {
    if (json is! Map<String, dynamic> || json['op'] is! String) {
      return null;
    }
    bool isStrings(Object? value) => value == null || value is List && value.every((item) => item is String);
    bool isMaps(Object? value, List<String> keys) =>
        value == null ||
        value is List && value.every((item) => item is Map && keys.every((key) => item[key] is String));
    const texts = ['album', 'person', 'was', 'name', 'change', 'from'];
    final isGood =
        texts.every((key) => json[key] == null || json[key] is String) &&
        (json['value'] == null || json['value'] is bool) &&
        isStrings(json['items']) &&
        isMaps(json['captions'], const ['id', 'was', 'text']) &&
        isMaps(json['others'], const ['id', 'was']);
    return isGood ? AgentOp(json) : null;
  }

  String get op => json['op'] as String;
  bool? get value => json['value'] as bool?;
  List<String> get items => (json['items'] as List? ?? const []).cast<String>();
  List<({String id, String was, String text})> get captions => [
    for (final item in json['captions'] as List? ?? const [])
      (id: item['id'] as String, was: item['was'] as String, text: item['text'] as String),
  ];
  List<({String id, String was})> get others => [
    for (final item in json['others'] as List? ?? const []) (id: item['id'] as String, was: item['was'] as String),
  ];
  String? get album => json['album'] as String?;
  String? get person => json['person'] as String?;
  String? get was => json['was'] as String?;
  String? get name => json['name'] as String?;
  String? get change => json['change'] as String?;
  String? get from => json['from'] as String?;

  /// Why it can't even be tried; null: it can
  String? get problem {
    String? list(List<String> ids) => ids.isEmpty
        ? 'No items given.'
        : ids.length > AgentFormat.maxItems
        ? 'Too many items (at most ${AgentFormat.maxItems}).'
        : ids.every(AgentText.isId)
        ? null
        : 'Not a valid item ID.';
    String? text(String? text, int length, {bool mayBeEmpty = false}) =>
        text == null || !mayBeEmpty && text.trim().isEmpty
        ? 'The text is missing.'
        : text.runes.length > length
        ? 'The text is too long (at most $length characters).'
        : null;
    String? id(String? id, String what) => AgentText.isId(id) ? null : 'The $what ID is missing or not valid.';
    switch (op) {
      case 'set_favorite':
        return value == null ? 'The value is missing.' : list(items);
      case 'set_captions':
        final all = captions;
        if (all.isEmpty) {
          return 'No captions given.';
        }
        if (all.length > AgentFormat.maxItems) {
          return 'Too many items (at most ${AgentFormat.maxItems}).';
        }
        return list([for (final caption in all) caption.id]) ??
            all.map((caption) => text(caption.text, AgentFormat.maxCaption, mayBeEmpty: true)).nonNulls.firstOrNull;
      case 'create_album':
        if (!AgentText.isId(album) || !album!.startsWith('new-')) {
          return 'The new album’s ID is missing or not valid.';
        }
        return text(name, AgentFormat.maxName) ?? (items.isEmpty ? null : list(items));
      case 'rename_album':
        return id(album, 'album') ?? (was == null ? 'The previous name is missing.' : text(name, AgentFormat.maxName));
      case 'add_to_album' || 'remove_from_album':
        return id(album, 'album') ?? list(items);
      case 'name_person':
        return id(person, 'person') ??
            (was == null ? 'The previous name is missing.' : text(name, AgentFormat.maxName, mayBeEmpty: true));
      case 'create_person':
        if (!AgentText.isId(person) || !person!.startsWith(newPerson)) {
          return 'The new person’s ID is missing or not valid.';
        }
        return list(items) ?? (name == null ? null : text(name, AgentFormat.maxName, mayBeEmpty: true));
      case 'add_to_person':
        return id(person, 'person') ?? (from == null ? null : id(from, 'other person’s')) ?? list(items);
      case 'remove_from_person':
        return id(person, 'person') ?? list(items);
      case 'merge_people':
        final all = others;
        return all.isEmpty
            ? 'No other people given.'
            : all.length > 100
            ? 'Too many people (at most 100).'
            : id(person, 'person') ??
                  (all.every((other) => AgentText.isId(other.id)) ? null : 'Not a valid person ID.');
      case 'hide_person':
        return id(person, 'person') ?? (was == null ? 'The person’s name is missing.' : null);
      case 'delete_items' || 'free_up':
        return list(items);
      case 'delete_album':
        return id(album, 'album') ?? (was == null ? 'The album’s name is missing.' : null);
      case 'cancel':
        return AgentText.isChangeId(change) ? null : 'The change ID is not valid.';
      default:
        return 'This version of the app does not know this kind of change.';
    }
  }
}

/// A file that can't be a change. Without an [id] there is nothing to report to.
class AgentRejected implements Exception {
  final String? id;
  final String reason;

  const AgentRejected(this.id, this.reason);
}

/// One file of `agent-changes/`: written once by the server, never edited.
class AgentChange {
  final String id;
  final String? client;
  final String? note;

  /// null: an entry that could not be read. It is refused on its own.
  final List<AgentOp?> ops;

  /// The generation of the list the assistant saw; 0: it saw none
  final int base;

  const AgentChange({required this.id, required this.ops, this.client, this.note, this.base = 0});

  /// The ID in a file name, also after Drime gave the file another one ("chg_… (1).json")
  static String? idOf(String file) {
    final id = file.split(RegExp('[. ]')).first;
    return AgentText.isChangeId(id) ? id : null;
  }

  static AgentChange parse(List<int> bytes, String file) {
    final named = idOf(file);
    if (bytes.length > AgentFormat.maxChangeBytes) {
      throw AgentRejected(named, 'The change file is too large.');
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      json = null;
    }
    if (json is! Map<String, dynamic> || json['format'] != 'homeroll-agent-change' || json['ops'] is! List) {
      throw AgentRejected(named, 'The change file could not be read.');
    }
    final id = json['id'];
    if (id is! String || !AgentText.isChangeId(id)) {
      throw AgentRejected(named, 'The change has no valid ID.');
    }
    if (named != null && named != id) {
      throw AgentRejected(named, 'The change’s ID does not match its file.');
    }
    if (json['version'] != AgentFormat.version) {
      throw AgentRejected(id, 'The change was made for another version of the app.');
    }
    final ops = json['ops'] as List;
    if (ops.isEmpty) {
      throw AgentRejected(id, 'The change is empty.');
    }
    if (ops.length > AgentFormat.maxOps) {
      throw AgentRejected(id, 'Too many changes in one file.');
    }
    String? said(String key, int length) {
      final text = json is Map && json[key] is String ? AgentText.line('${json[key]}', length) : '';
      return text.isEmpty ? null : text;
    }

    return AgentChange(
      id: id,
      client: said('client', 60),
      note: said('note', 300),
      ops: ops.map(AgentOp.read).toList(),
      base: switch (json['base']) {
        final int base => base,
        _ => 0,
      },
    );
  }
}

/// What became of one [AgentOp]
class AgentResult {
  final String op;
  String status;
  int applied;

  /// Were as asked for already
  int already;
  int skipped;
  int rejected;
  final List<String> reasons;

  AgentResult(
    this.op, {
    this.status = 'applied',
    this.applied = 0,
    this.already = 0,
    this.skipped = 0,
    this.rejected = 0,
  }) : reasons = [];

  AgentResult.rejected(String op, String why) : this._refused(op, why);
  AgentResult._refused(this.op, String why)
    : status = 'rejected',
      applied = 0,
      already = 0,
      skipped = 0,
      rejected = 1,
      reasons = [why];

  AgentResult.fromJson(Map<String, dynamic> json)
    : op = json['op'] as String,
      status = json['status'] as String,
      applied = json['applied'] as int? ?? 0,
      already = json['already'] as int? ?? 0,
      skipped = json['skipped'] as int? ?? 0,
      rejected = json['rejected'] as int? ?? 0,
      reasons = (json['reasons'] as List? ?? const []).cast<String>().toList();

  void _say(String why) {
    if (!reasons.contains(why) && reasons.length < 6) {
      reasons.add(why);
    }
  }

  void skip(int count, String why) {
    if (count > 0) {
      skipped += count;
      _say(why);
    }
  }

  void reject(int count, String why) {
    if (count > 0) {
      rejected += count;
      _say(why);
    }
  }

  /// The status that the numbers say
  void settle() {
    final not = skipped + rejected;
    status = applied + already > 0
        ? (not > 0 ? 'partial' : 'applied')
        : not == 0
        ? 'applied'
        : skipped > 0
        ? 'skipped'
        : 'rejected';
  }

  Map<String, Object?> toJson() => {
    'op': op,
    'status': status,
    'applied': applied,
    if (already > 0) 'already': already,
    if (skipped > 0) 'skipped': skipped,
    if (rejected > 0) 'rejected': rejected,
    if (reasons.isNotEmpty) 'reasons': reasons,
  };
}

/// One change file with what became of it
class AgentBatch {
  static const waitingStatus = 'waiting_for_review';

  final String id;
  final DateTime received;
  final String? client;
  final String? note;

  /// Operations in the file. Fewer results: it was interrupted, and goes on there.
  final int count;
  final List<AgentResult> results;

  /// What takes it back, last change first
  List<AgentOp> undo;
  int generation;
  bool isUndone;
  int attempts;

  AgentBatch({
    required this.id,
    required this.received,
    required this.count,
    this.client,
    this.note,
    List<AgentResult>? results,
    List<AgentOp>? undo,
    this.generation = 0,
    this.isUndone = false,
    this.attempts = 0,
  }) : results = results ?? [],
       undo = undo ?? [];

  factory AgentBatch.fromJson(Map<String, dynamic> json) => AgentBatch(
    id: json['id'] as String,
    received: DateTime.fromMillisecondsSinceEpoch(json['received'] as int),
    client: json['client'] as String?,
    note: json['note'] as String?,
    count: json['count'] as int,
    results: [for (final item in json['results'] as List) AgentResult.fromJson(item as Map<String, dynamic>)],
    undo: [for (final item in json['undo'] as List) AgentOp(item as Map<String, dynamic>)],
    generation: json['generation'] as int,
    isUndone: json['undone'] == true,
    attempts: json['attempts'] as int? ?? 0,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'received': received.millisecondsSinceEpoch,
    'client': client,
    'note': note,
    'count': count,
    'results': [for (final result in results) result.toJson()],
    'undo': [for (final op in undo) op.json],
    'generation': generation,
    'undone': isUndone,
    'attempts': attempts,
  };

  bool get isFinished => results.length >= count;
  bool get isWaiting => results.any((result) => result.status == waitingStatus);
  bool get canUndo => isFinished && undo.isNotEmpty && !isUndone;

  String get status {
    if (isUndone) {
      return 'undone';
    }
    final all = {for (final result in results) result.status};
    if (all.contains(waitingStatus)) {
      return waitingStatus;
    }
    if (all.length == 1) {
      return all.single;
    }
    if (all.contains('applied') || all.contains('partial')) {
      return 'partial';
    }
    return ['failed', 'declined', 'cancelled', 'skipped'].where(all.contains).firstOrNull ?? 'rejected';
  }
}

/// Something only the person may do: it waits in the app.
class AgentRequest {
  final String change;
  final int index;
  final String kind;
  final List<String> items;
  final String? album;
  final String? albumName;
  final String? client;
  final String? note;
  final DateTime received;

  const AgentRequest({
    required this.change,
    required this.index,
    required this.kind,
    required this.items,
    required this.received,
    this.album,
    this.albumName,
    this.client,
    this.note,
  });

  String get id => '$change#$index';

  factory AgentRequest.fromJson(Map<String, dynamic> json) => AgentRequest(
    change: json['change'] as String,
    index: json['index'] as int,
    kind: json['kind'] as String,
    items: (json['items'] as List).cast<String>(),
    album: json['album'] as String?,
    albumName: json['albumName'] as String?,
    client: json['client'] as String?,
    note: json['note'] as String?,
    received: DateTime.fromMillisecondsSinceEpoch(json['received'] as int),
  );

  Map<String, Object?> toJson() => {
    'change': change,
    'index': index,
    'kind': kind,
    'items': items,
    'album': album,
    'albumName': albumName,
    'client': client,
    'note': note,
    'received': received.millisecondsSinceEpoch,
  };
}

/// Everything about changes that this phone remembers
class AgentState {
  static const history = 200;

  int generation = 0;

  /// "new-…" → the album made for it
  final Map<String, String> albumIds = {};

  /// "person-ai-…" → the person made for it
  final Map<String, String> personIds = {};
  final List<AgentBatch> batches = [];
  final List<AgentRequest> requests = [];

  /// Finished changes that are older than [batches]
  final List<String> seen = [];

  /// Results that are not in Drime yet
  bool isUnsent = false;

  AgentState();

  factory AgentState.fromJson(Map<String, dynamic> json) => AgentState()
    ..generation = json['generation'] as int
    ..albumIds.addAll((json['albumIds'] as Map).cast<String, String>())
    ..personIds.addAll((json['personIds'] as Map).cast<String, String>())
    ..batches.addAll([for (final item in json['batches'] as List) AgentBatch.fromJson(item as Map<String, dynamic>)])
    ..requests.addAll([
      for (final item in json['requests'] as List) AgentRequest.fromJson(item as Map<String, dynamic>),
    ])
    ..seen.addAll((json['seen'] as List).cast<String>())
    ..isUnsent = json['unsent'] == true;

  Map<String, Object?> toJson() => {
    'generation': generation,
    'albumIds': albumIds,
    'personIds': personIds,
    'batches': [for (final batch in batches) batch.toJson()],
    'requests': [for (final request in requests) request.toJson()],
    'seen': seen,
    'unsent': isUnsent,
  };

  AgentBatch? batch(String id) => batches.where((batch) => batch.id == id).firstOrNull;

  bool isDone(String id) => (batch(id)?.isFinished ?? false) || seen.contains(id);

  void put(AgentBatch batch) {
    final at = batches.indexWhere((other) => other.id == batch.id);
    if (at < 0) {
      batches.add(batch);
    } else {
      batches[at] = batch;
    }
    isUnsent = true;
    while (batches.length > history) {
      final old = batches.indexWhere((batch) => batch.isFinished && !batch.isWaiting);
      if (old < 0) {
        break;
      }
      seen.add(batches.removeAt(old).id);
    }
    if (seen.length > 2000) {
      seen.removeRange(0, seen.length - 2000);
    }
  }

  /// `agent-results-v1.json`: what the server tells the assistant
  Map<String, Object?> results(DateTime now) => {
    'format': 'homeroll-agent-results',
    'version': AgentFormat.version,
    'updated': AgentText.time(now),
    'album_ids': albumIds,
    'changes': [
      for (final batch in batches)
        if (batch.isFinished)
          {
            'id': batch.id,
            'status': batch.status,
            'generation': batch.generation,
            'at': AgentText.time(batch.received),
            'note': ?batch.note,
            'ops': [for (final result in batch.results) result.toJson()],
          },
    ],
  };
}
