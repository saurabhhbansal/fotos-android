/// One time the app worked while nobody was looking, as "Recent Activity" shows it. Numbers only, nothing about photos.
class BackgroundVisit {
  /// Longer than Android lets such work run: one without an end by now was ended by Android
  static const longest = Duration(minutes: 15);

  final BackgroundVisitKind kind;
  final DateTime at;

  /// null: it has not ended, or was never let to
  final Duration? length;

  /// How many photos and videos went to Drime
  final int saved;

  /// Android stopped it before it was done
  final bool isStopped;

  const BackgroundVisit(this.kind, this.at, {this.length, this.saved = 0, this.isStopped = false});

  bool isRunning(DateTime now) => length == null && !isStopped && now.difference(at) < longest;

  bool wasCutShort(DateTime now) => isStopped || length == null && !isRunning(now);

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'at': at.millisecondsSinceEpoch,
    'seconds': ?length?.inSeconds,
    'saved': saved,
    if (isStopped) 'stopped': true,
  };

  /// null: of a kind this version does not know
  static BackgroundVisit? fromJson(Map<String, dynamic> json) =>
      switch (BackgroundVisitKind.values.asNameMap()[json['kind']]) {
        null => null,
        final kind => BackgroundVisit(
          kind,
          DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
          length: switch (json['seconds']) {
            final int seconds => Duration(seconds: seconds),
            _ => null,
          },
          saved: json['saved'] as int? ?? 0,
          isStopped: json['stopped'] == true,
        ),
      };
}

enum BackgroundVisitKind {
  /// Woken for new photos, or by the clock
  check,

  /// On the charger, for the pictures
  look,

  /// The backup that went on after the app was left
  continued,
}
