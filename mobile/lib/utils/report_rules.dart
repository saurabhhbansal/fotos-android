/// A problem report as the website takes it (`/report`, fotos-website: src/report.js) and the rules around it. The rules
/// are those of the iPhone app (`ReportRules.swift`).
enum ReportKind { crash, problem }

class ReportRequest {
  /// Keeps every field within what the website accepts, whatever was typed
  ReportRequest({
    required this.kind,
    required String app,
    required String title,
    required String note,
    required String reply,
    required this.report,
  }) : app = ReportRules.cut(app, 40),
       title = ReportRules.cut(title, 120),
       note = ReportRules.cut(note.trim(), 4000),
       reply = ReportRules.cut(reply.trim(), 200);

  final ReportKind kind;
  final String app;
  final String title;
  final String note;
  final String reply;
  final String report;

  // the field names are the request's; only ever add one
  Map<String, Object> toJson() => {
    'v': 1,
    'platform': 'android',
    'kind': kind.name,
    'app': app,
    'title': title,
    'note': note,
    'reply': reply,
    'report': report,
  };
}

abstract final class ReportRules {
  /// Characters of the report that is sent. The website takes more; this is about the person's data plan.
  static const longestReport = 150000;

  /// Nobody remembers what they were doing after that long
  static const fresh = Duration(days: 3);

  /// An app that keeps crashing doesn't keep asking
  static const pause = Duration(days: 1);

  /// Whether to ask for a report about a crash at [crashed], when one was last asked for at [asked]
  static bool asks({required DateTime crashed, required DateTime? asked, required DateTime now}) {
    if (now.difference(crashed) >= fresh) {
      return false;
    }
    // a crash before the last question was part of it
    return asked == null || (crashed.isAfter(asked) && now.difference(asked) >= pause);
  }

  /// The first line of what somebody wrote, for the mail's subject
  static String titleOf(String note) => cut(note.trim().split('\n').first.trim(), 60);

  /// At most [most] characters, and no half characters
  static String cut(String text, int most) {
    if (text.length <= most) {
      return text;
    }
    // the first half of a pair stays with its second
    final end = (text.codeUnitAt(most - 1) & 0xFC00) == 0xD800 ? most - 1 : most;
    return text.substring(0, end);
  }
}
