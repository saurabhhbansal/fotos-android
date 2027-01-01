/// What goes into a log somebody may send: without names of files, albums or people, without addresses and keys. The
/// rules are those of `LogText.clean` of the iPhone app, with the paths of Android.
abstract final class LogText {
  /// A message longer than this is cut
  static const _longest = 600;

  /// A stack that comes with an error is kept with it
  static const _longestError = 4000;

  /// For a stack trace: its lines and file names of code stay as they are, so that it can still be read.
  static final _places = <(RegExp, String)>[
    (RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}'), '<mail>'),
    // an address of a file, or one with a scheme of its own
    (RegExp(r'''\b(?:content|file)://[^\s"'”’)\]]*'''), '<file>'),
    // a path of the phone, also with spaces in the names of folders
    (RegExp(r'''(?<![\w.:])/(?:storage|sdcard|data|mnt)/(?:[^\n'"/:]*/)*[^\s'",)\]:]*'''), '<file>'),
    (
      RegExp(
        r'[^\s/\\<>:,;()\[\]'
        '\'"'
        r']+\.(?:heic|heif|jpe?g|png|gif|tiff?|dng|raw|arw|cr2|cr3|nef|orf|rw2|avif|jxl|webp|mov|mp4|m4v|3gp|mkv|webm|'
        r'avi|hevc|aae|xmp|plist|json|sqlite)\b',
        caseSensitive: false,
      ),
      '<file>',
    ),
  ];

  static final _all = <(RegExp, String)>[
    // quoted: names of files, albums, people
    (RegExp(r'“[^”\n]*”|„[^“”\n]*[“”]|«[^»\n]*»|"[^"\n]*"'), '<name>'),
    (RegExp(r'\bbearer\s+\S+', caseSensitive: false), '<key>'),
    ..._places,
    (RegExp(r'\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}'), '<id>'),
    // hashes and tokens
    (RegExp(r'\b(?=[A-Za-z0-9_\-+/=]*\d)(?=[A-Za-z0-9_\-+/=]*[A-Za-z])[A-Za-z0-9_\-+/=]{24,}'), '<key>'),
  ];

  static String message(String text) => _cut(_apply(_all, text), _longest);

  static String error(String text) => _cut(_apply(_all, text), _longestError);

  static String stack(String text) => _apply(_places, text);

  static String _apply(List<(RegExp, String)> rules, String text) =>
      rules.fold(text, (text, rule) => text.replaceAll(rule.$1, rule.$2));

  static String _cut(String text, int longest) => text.length > longest ? '${text.substring(0, longest)}…' : text;
}
