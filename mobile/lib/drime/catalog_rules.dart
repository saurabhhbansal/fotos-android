/// The rules that decide which files are one photo, the same as in the iPhone app (`CatalogRules.swift`).
abstract final class CatalogRules {
  // Names

  static String _withoutExtension(String name) {
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? name : name.substring(0, dot);
  }

  static final _copyMark = RegExp(r'[ _]?\(drime[ _]preview\)', caseSensitive: false);

  /// The name of the original, without its ending, when [name] is that of a small copy: "IMG_1 (Drime preview).jpg", also
  /// as other apps rename it ("…_(Drime_preview) (1).jpg"). null for any other file.
  static String? copiedName(String name) {
    final mark = _copyMark.firstMatch(name);
    return mark == null ? null : name.substring(0, mark.start);
  }

  static final _numbered = RegExp(r' \(\d+\)$');
  static final _edited = RegExp(r'^img_e(\d*)$');

  /// Lower case, without the extension and " (1)"
  static String plainStem(String name) => _withoutExtension(name).toLowerCase().replaceFirst(_numbered, '');

  /// "IMG_E1234.JPG" and "img_1234 (1).heic" are "img_1234".
  static String stem(String name) {
    final plain = plainStem(name);
    return switch (_edited.firstMatch(plain)) {
      final match? => 'img_${match[1]}',
      null => plain,
    };
  }

  /// Apple's name of a photo with its edits ("IMG_E1234")
  static bool isEdited(String name) => plainStem(name) != stem(name);

  // Time

  /// Offsets from UTC that are not whole hours (India, Nepal, Iran, central Australia, …), in seconds
  static final _oddOffsets = [
    for (final hours in const [2.5, 3.5, 4.5, 5.5, 5.75, 6.5, 8.75, 9.5, 10.5, 12.75, 13.75]) hours * 3600,
  ];

  /// Taken at the same moment, within [slack] seconds. Some apps store the local time as if it were UTC, so a difference
  /// that is a real time zone counts as the same moment.
  static bool sameMoment(DateTime a, DateTime b, {double slack = 2}) {
    final apart = a.difference(b).inMicroseconds.abs() / 1e6;
    if (apart > 14 * 3600 + slack) {
      return false;
    }
    final rest = apart % 3600;
    return rest <= slack || rest >= 3600 - slack || _oddOffsets.any((offset) => (apart - offset).abs() <= slack);
  }

  // The motion of Live Photos

  /// It is about 3 seconds long: a larger video is a real one, whatever it is called.
  static const motionLimit = 30000000;

  /// Without a time to compare only a clip this small counts.
  static const undatedMotionLimit = 12000000;

  /// Picture and motion can be stamped a few seconds apart.
  static const motionSlack = 5.0;

  /// Finds the pictures that [videos] are the motion of, also in other folders and for edited files. A real video that
  /// only shares the number in its name stays a video: it was taken at another time or is too big.
  static ({Map<int, int> pictureOf, Map<int, int> motionOf}) pairMotions(
    Iterable<CatalogFile> videos,
    Iterable<CatalogFile> pictures,
  ) {
    final pictureOf = <int, int>{};
    final motionOf = <int, int>{};
    final wanted = {for (final video in videos) stem(video.name)};
    if (wanted.isEmpty) {
      return (pictureOf: pictureOf, motionOf: motionOf);
    }
    final byStem = <String, List<CatalogFile>>{};
    for (final picture in pictures) {
      final name = stem(picture.name);
      if (wanted.contains(name)) {
        (byStem[name] ??= []).add(picture);
      }
    }
    final best = <int, int>{};
    for (final video in videos.toList()..sort((a, b) => a.id.compareTo(b.id))) {
      ({int picture, int score})? hit;
      for (final picture
          in (byStem[stem(video.name)] ?? const <CatalogFile>[]).toList()..sort((a, b) => a.id.compareTo(b.id))) {
        final score = _motionScore(video, picture);
        if (score > (hit?.score ?? 0)) {
          hit = (picture: picture.id, score: score);
        }
      }
      if (hit != null) {
        pictureOf[video.id] = hit.picture;
        if (hit.score > (best[hit.picture] ?? 0)) {
          best[hit.picture] = hit.score;
          motionOf[hit.picture] = video.id;
        }
      }
    }
    return (pictureOf: pictureOf, motionOf: motionOf);
  }

  static int _motionScore(CatalogFile video, CatalogFile picture) {
    if (video.size > motionLimit) {
      return 0;
    }
    final isSameName = _withoutExtension(video.name).toLowerCase() == _withoutExtension(picture.name).toLowerCase();
    final isSameFolder = video.folder == picture.folder;
    if ((video.date, picture.date) case (final a?, final b?) when sameMoment(a, b, slack: motionSlack)) {
      return 10 + (isSameName ? 4 : 0) + (isSameFolder ? 2 : 0);
    }
    // no time to compare, only that of the file: side by side under one name, and small enough
    final isUnknown = video.date == null || picture.date == null || !video.isDated || !picture.isDated;
    return isUnknown && isSameName && isSameFolder && video.size > 0 && video.size <= undatedMotionLimit ? 1 : 0;
  }
}

/// A file as far as the rules look at it. `isDated`: the date is the time it was taken, not only that of the file.
typedef CatalogFile = ({int id, Object? folder, String name, int size, DateTime? date, bool isDated});
