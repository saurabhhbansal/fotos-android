import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/smart/fold.dart';

/// What the search page looks for besides words: photos near a town, or a kind of photos, for which the API has no field.
/// They go along as tags, which Drime does not have.
typedef SearchArea = ({String name, double lat, double lon, double km});

abstract final class SearchTags {
  static const onlyText = 'text';

  static String kind(PhotoKind kind) => 'kind:${kind.name}';

  static String area(SearchArea area) => 'near:${area.lat},${area.lon},${area.km}';

  static ({double lat, double lon, double km})? areaOf(String tag) {
    final numbers = tag.startsWith('near:')
        ? tag.substring(5).split(',').map(double.tryParse).toList()
        : const <Null>[];
    return switch (numbers) {
      [final lat?, final lon?, final km?] => (lat: lat, lon: lon, km: km),
      _ => null,
    };
  }

  static PhotoKind? kindOf(String tag) =>
      tag.startsWith('kind:') ? PhotoKind.values.asNameMap()[tag.substring(5)] : null;
}

/// What somebody typed, taken apart: kinds of photos, a town or country, names and a time become filters, as in the iPhone
/// app (`SearchPlan`). Only whole words count: "goat" is not Goa. The rest is looked for on the pictures and in their texts.
class SearchPlan {
  PhotoKind? kind;
  String? city;
  String? country;
  final people = <String>[];
  DateTime? from;

  /// The first moment that is too late
  DateTime? until;
  final List<_Word> _rest;

  SearchPlan._(this._rest);

  /// What is left over, as it was typed
  String get rest => _rest.map((word) => word.text).join(' ');

  /// [people]: ID and name
  factory SearchPlan(
    String sentence, {
    Iterable<String> cities = const [],
    Iterable<String> countries = const [],
    Iterable<(String, String)> people = const [],
  }) {
    final plan = SearchPlan._([
      for (final part in sentence.split(RegExp(r'\s+')))
        if (_plain(part) case final plain when plain.isNotEmpty) (text: part, plain: plain),
    ]);
    plan.kind = kindWords.entries
        .where((kind) => kind.value.map(_split).any(plan._has))
        .map((kind) => kind.key)
        .firstOrNull;
    kindWords[plan.kind]?.map(_split).forEach(plan._take);
    // the longest first: "Bad Boll" is not Boll
    String? place(Iterable<String> names) {
      final found = names.where((name) => plan._has(_split(name))).toList()
        ..sort((a, b) => b.length != a.length ? b.length.compareTo(a.length) : a.compareTo(b));
      if (found.isNotEmpty) {
        plan._take(_split(found.first));
      }
      return found.firstOrNull;
    }

    plan.city = place(cities);
    if (plan.city == null) {
      plan.country = place(countries);
    }
    final named = people.where((person) => plan._has(_split(person.$2))).toList();
    for (final (id, name) in named) {
      plan.people.add(id);
      plan._take(_split(name));
    }
    plan._time();
    // "photos of" Anna
    if (plan._isAny && plan._rest.every((word) => _fillers.contains(word.plain))) {
      plan._rest.clear();
    }
    return plan;
  }

  bool get _isAny => kind != null || city != null || country != null || people.isNotEmpty || from != null;

  void _time() {
    final year = _rest
        .where((word) => word.plain.length == 4)
        .map((word) => int.tryParse(word.plain))
        .where((year) => year != null && year >= 1990 && year <= 2100)
        .firstOrNull;
    if (year == null) {
      return;
    }
    _take(['$year']);
    final word = _rest.where((word) => _months.containsKey(word.plain)).firstOrNull;
    final month = _months[word?.plain];
    if (word != null) {
      _rest.remove(word);
    }
    from = DateTime.utc(year, month ?? 1);
    until = month == null ? DateTime.utc(year + 1) : DateTime.utc(year, month + 1);
  }

  bool _has(List<String> words) => _placeOf(words) != null;

  int? _placeOf(List<String> words) {
    if (words.isEmpty) {
      return null;
    }
    for (var at = 0; at + words.length <= _rest.length; at++) {
      if (words.indexed.every((word) => _rest[at + word.$1].plain == word.$2)) {
        return at;
      }
    }
    return null;
  }

  void _take(List<String> words) {
    for (var at = _placeOf(words); at != null; at = _placeOf(words)) {
      _rest.removeRange(at, at + words.length);
    }
  }

  static final _edges = RegExp(r"^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$", unicode: true);
  static final _genitive = RegExp(r"['’]s$");

  /// Small letters without signs around them. "Anna's" is Anna.
  static String _plain(String word) => foldText(word).replaceAll(_edges, '').replaceAll(_genitive, '');

  static List<String> _split(String name) => [
    for (final part in name.split(RegExp(r'\s+')))
      if (_plain(part) case final plain when plain.isNotEmpty) plain,
  ];

  /// The words to look for, without those that say nothing. If there are only such, all of them.
  static List<String> words(String sentence) {
    final all = foldText(sentence).split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((word) => word.isNotEmpty);
    final telling = all.where((word) => !_fillers.contains(word)).toList();
    return telling.isEmpty ? all.toList() : telling;
  }

  static const _fillers = {
    'a',
    'an',
    'the',
    'my',
    'our',
    'of',
    'in',
    'on',
    'at',
    'with',
    'and',
    'photo',
    'photos',
    'picture',
    'pictures',
    'pic', //
    'pics',
    'image',
    'images',
    'ein',
    'eine',
    'der',
    'die',
    'das',
    'mein',
    'meine',
    'im',
    'am',
    'mit',
    'und',
    'von',
    'foto',
    'fotos', 'bild', 'bilder',
  };

  static const _months = {
    'january': 1, 'jan': 1, 'february': 2, 'feb': 2, 'march': 3, 'mar': 3, 'april': 4, 'apr': 4, //
    'may': 5, 'june': 6, 'jun': 6, 'july': 7, 'jul': 7, 'august': 8, 'aug': 8, 'september': 9, 'sep': 9, 'sept': 9,
    'october': 10,
    'oct': 10,
    'november': 11,
    'nov': 11,
    'december': 12,
    'dec': 12,
    'januar': 1,
    'februar': 2,
    'marz': 3,
    'maerz': 3, 'mai': 5, 'juni': 6, 'juli': 7, 'oktober': 10, 'okt': 10, 'dezember': 12, 'dez': 12,
  };

  /// What these kinds are called when somebody types it. The others are pages to open, not something to look for.
  static const kindWords = {
    PhotoKind.screenRecordings: ['screen recordings', 'screen recording', 'bildschirmaufnahme', 'bildschirmvideo'],
    PhotoKind.screenshots: ['screenshots', 'screenshot', 'bildschirmfoto'],
    PhotoKind.selfies: ['selfies', 'selfie'],
    PhotoKind.timeLapse: ['time-lapse', 'time lapse', 'timelapse', 'time-lapses', 'timelapses'],
    PhotoKind.sloMo: ['slo-mo', 'slomo', 'slow motion'],
    PhotoKind.cinematic: ['cinematic'],
    PhotoKind.videos: ['videos', 'video', 'film', 'filme'],
    PhotoKind.livePhotos: ['live photos', 'live photo', 'livephoto', 'livephotos'],
    PhotoKind.portrait: ['portrait', 'portraits', 'portratmodus'],
    PhotoKind.panoramas: ['panoramas', 'panorama'],
    PhotoKind.longExposure: ['long exposure', 'long exposures'],
    PhotoKind.spatial: ['spatial'],
    PhotoKind.bursts: ['bursts', 'burst'],
    PhotoKind.animated: ['animated', 'gif', 'gifs'],
    PhotoKind.raw: ['raw'],
    PhotoKind.proRes: ['prores'],
    PhotoKind.receipts: [
      'receipts',
      'receipt',
      'invoice',
      'invoices',
      'beleg',
      'belege',
      'quittung',
      'kassenbon',
      'kassenzettel',
      'rechnung', //
    ],
    PhotoKind.documents: ['documents', 'document', 'scan', 'scans', 'dokument', 'dokumente', 'brief'],
    PhotoKind.handwriting: ['handwriting', 'handschrift'],
    PhotoKind.illustrations: ['illustrations', 'illustration', 'illustrationen'],
    PhotoKind.qrCodes: ['qr codes', 'qr code', 'qr-codes', 'qr-code', 'qrcode', 'qr'],
    PhotoKind.pets: ['pets', 'pet', 'haustier', 'haustiere'],
    PhotoKind.imports: ['imports'],
  };
}

typedef _Word = ({String text, String plain});
