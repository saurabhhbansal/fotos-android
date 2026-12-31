/// What a rule of a smart album looks at. The names are saved, never change them.
enum SmartField {
  favorite(.yesOrNo),
  photo(.nothing),
  video(.nothing),
  live(.yesOrNo),
  lastDays(.days),
  between(.range),
  person(.choice),
  city(.choice),
  country(.choice),
  make(.choice),
  model(.choice),
  lens(.choice),
  filename(.words),
  kind(.choice);

  final SmartInput input;
  const SmartField(this.input);
}

/// What has to be given for it
enum SmartInput { nothing, yesOrNo, days, range, choice, words }

/// One rule. Each field looks at its own of these values.
class SmartRule {
  final SmartField field;
  final String text;
  final int days;
  final DateTime? from;
  final DateTime? to;
  final bool isOn;

  const SmartRule({
    this.field = SmartField.favorite,
    this.text = '',
    this.days = 30,
    this.from,
    this.to,
    this.isOn = true,
  });

  SmartRule copyWith({SmartField? field, String? text, int? days, DateTime? from, DateTime? to, bool? isOn}) =>
      SmartRule(
        field: field ?? this.field,
        text: text ?? this.text,
        days: days ?? this.days,
        from: from ?? this.from,
        to: to ?? this.to,
        isOn: isOn ?? this.isOn,
      );

  /// Whether what it asks for was left empty: then it counts for nothing.
  bool get isBlank => switch (field.input) {
    .choice || .words => text.trim().isEmpty,
    .range => from == null && to == null,
    .nothing || .yesOrNo || .days => false,
  };

  /// As the search of the library takes it (`DrimeServer._find`)
  Map<String, Object?> filter(DateTime now) => switch (field) {
    .favorite => {'isFavorite': isOn},
    .photo => {'type': 'IMAGE'},
    .video => {'type': 'VIDEO'},
    .live => {
      isOn ? 'kinds' : 'notKinds': ['livePhotos'],
    },
    .lastDays => {'takenAfter': now.subtract(Duration(days: days)).toIso8601String()},
    // both days belong to it
    .between => {
      if (from case final day?) 'takenAfter': DateTime(day.year, day.month, day.day).toIso8601String(),
      if (to case final day?)
        'takenBefore': DateTime(
          day.year,
          day.month,
          day.day + 1,
        ).subtract(const Duration(milliseconds: 1)).toIso8601String(),
    },
    .person => {
      'personIds': [text],
    },
    .city => {'city': text},
    .country => {'country': text},
    .make => {'make': text},
    .model => {'model': text},
    .lens => {'lensModel': text},
    .filename => {'originalFileName': text.trim()},
    .kind => {
      'kinds': [text],
    },
  };

  Map<String, Object?> toJson() => {
    'field': field.name,
    'text': text,
    'days': days,
    'from': from?.toIso8601String(),
    'to': to?.toIso8601String(),
    'isOn': isOn,
  };

  /// Null for a rule of a newer version
  static SmartRule? of(Map<String, dynamic> json) => switch (SmartField.values.asNameMap()[json['field']]) {
    null => null,
    final field => SmartRule(
      field: field,
      text: json['text'] as String? ?? '',
      days: json['days'] as int? ?? 30,
      from: DateTime.tryParse('${json['from']}'),
      to: DateTime.tryParse('${json['to']}'),
      isOn: json['isOn'] as bool? ?? true,
    ),
  };

  @override
  bool operator ==(Object other) =>
      other is SmartRule &&
      (other.field, other.text, other.days, other.from, other.to, other.isOn) == (field, text, days, from, to, isOn);

  @override
  int get hashCode => Object.hash(field, text, days, from, to, isOn);
}

/// An album that fills itself: everything that all of its rules fit
class SmartAlbum {
  final String id;
  final String name;
  final List<SmartRule> rules;

  const SmartAlbum({required this.id, this.name = '', this.rules = const [SmartRule()]});

  SmartAlbum copyWith({String? name, List<SmartRule>? rules}) =>
      SmartAlbum(id: id, name: name ?? this.name, rules: rules ?? this.rules);

  List<Map<String, Object?>> filters([DateTime? now]) => [
    for (final rule in rules)
      if (!rule.isBlank) rule.filter(now ?? DateTime.now()),
  ];

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'rules': [for (final rule in rules) rule.toJson()],
  };

  factory SmartAlbum.fromJson(Map<String, dynamic> json) => SmartAlbum(
    id: json['id'] as String,
    name: json['name'] as String,
    rules: [for (final rule in json['rules'] as List) ?SmartRule.of(rule as Map<String, dynamic>)],
  );
}

/// A folder for albums. An album is in one at most.
class AlbumFolder {
  final String id;
  final String name;
  final List<String> albums;

  const AlbumFolder({required this.id, required this.name, this.albums = const []});

  AlbumFolder copyWith({String? name, List<String>? albums}) =>
      AlbumFolder(id: id, name: name ?? this.name, albums: albums ?? this.albums);

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'albums': albums};

  factory AlbumFolder.fromJson(Map<String, dynamic> json) => AlbumFolder(
    id: json['id'] as String,
    name: json['name'] as String,
    albums: (json['albums'] as List).cast<String>(),
  );
}
