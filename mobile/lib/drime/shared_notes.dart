import 'dart:convert';
import 'dart:math';

import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';

/// What somebody noted about a photo they added to a shared album: things a copy made by Drime may lose. Times are
/// seconds since 1970, `offset` seconds from GMT, `ratio` width by height.
typedef SharedNote = ({
  int entry,
  double? added,
  double? taken,
  int? offset,
  double? ratio,
  int? durationMs,
  int? live,
  int? writer,
});

/// One person's notes in a shared album, in the form of the iPhone app (`SharedManifest.swift`): a file
/// "drime-photos-album-(user).json" in the folder. Everybody writes only their own, so two people adding at once never
/// overwrite each other. The folder itself is the truth, and what others write is not trusted.
class SharedNotes {
  static const version = 1;
  static const prefix = 'drime-photos-album-';
  static const maxBytes = 2 << 20;
  static const maxFiles = 30;
  static const maxItems = 10000;

  final int fileVersion;
  final int? writer;
  final String? writerName;
  final List<SharedNote> items;

  const SharedNotes({this.fileVersion = version, required this.writer, this.writerName, this.items = const []});

  static String fileName(int writer) => '$prefix$writer.json';
  static bool isFile(String name) => name.startsWith(prefix) && name.toLowerCase().endsWith('.json');
  static String writerOf(String name) => RegExp(r'^\d*').stringMatch(name.substring(prefix.length)) ?? '';

  static int? _whole(Object? value) => value is num && value.isFinite ? value.toInt() : null;

  /// null: not one of these files
  static SharedNotes? read(List<int> bytes) {
    if (bytes.length > maxBytes) {
      return null;
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
    if (json is! Map) {
      return null;
    }
    final writer = _whole(json['writer']);
    final name = json['writerName'] is String ? SharedText.title(json['writerName'] as String, '') : '';
    return SharedNotes(
      fileVersion: _whole(json['version']) ?? 1,
      writer: writer,
      writerName: name.isEmpty ? null : name,
      items: [
        for (final item in (json['items'] is List ? json['items'] as List : const []).take(maxItems))
          if (item is Map) ?_checked(item, writer),
      ],
    );
  }

  /// Values a photo can't have are dropped; the photo itself stays.
  static SharedNote? _checked(Map item, int? writer) {
    final entry = _whole(item['entry']);
    if (entry == null || entry <= 0) {
      return null;
    }
    final latest = DateTime.now().millisecondsSinceEpoch / 1000 + 86400;
    double? time(Object? value) =>
        value is num && value.isFinite && value > -4544000000 && value < latest ? value.toDouble() : null;
    int? within(Object? value, int from, int to) => switch (_whole(value)) {
      final number? when number >= from && number <= to => number,
      _ => null,
    };
    final ratio = item['ratio'];
    final live = _whole(item['live']);
    return (
      entry: entry,
      added: time(item['added']),
      taken: time(item['taken']),
      offset: within(item['offset'], -14 * 3600, 14 * 3600),
      ratio: ratio is num && ratio.isFinite && ratio >= 0.05 && ratio <= 20 ? ratio.toDouble() : null,
      durationMs: within(item['durationMs'], 0, 86400000),
      live: live != null && live > 0 && live != entry ? live : null,
      writer: writer,
    );
  }

  Map<String, Object?> toJson() => {
    'version': version,
    'writer': writer,
    'writerName': ?writerName,
    'items': [
      for (final note in items)
        {
          'entry': note.entry,
          'added': ?note.added,
          'taken': ?note.taken,
          'offset': ?note.offset,
          'ratio': ?note.ratio,
          'durationMs': ?note.durationMs,
          'live': ?note.live,
        },
    ],
  };

  /// After adding or removing photos: earlier notes stay, those about files that left the folder go.
  SharedNotes updated(List<SharedNote> added, Set<int> present) {
    final byEntry = {
      for (final note in items)
        if (present.contains(note.entry)) note.entry: note,
      for (final note in added) note.entry: note,
    };
    return SharedNotes(
      writer: writer,
      writerName: writerName,
      items: byEntry.values.toList()..sort((a, b) => a.entry.compareTo(b.entry)),
    );
  }

  /// All notes as one, whatever the order of the files: the earliest about a photo counts, later ones only fill what it
  /// leaves out.
  static Map<int, SharedNote> merge(List<SharedNotes> files) {
    final all = <int, List<SharedNote>>{};
    for (final file in files) {
      for (final note in file.items) {
        (all[note.entry] ??= []).add(note);
      }
    }
    int order(SharedNote a, SharedNote b) {
      final added = (a.added ?? double.maxFinite).compareTo(b.added ?? double.maxFinite);
      final writer = (a.writer ?? 1 << 62).compareTo(b.writer ?? 1 << 62);
      return added != 0
          ? added
          : writer != 0
          ? writer
          : '$a'.compareTo('$b');
    }

    return all.map((entry, notes) {
      notes.sort(order);
      final first = notes.first;
      final dated = notes.where((note) => note.taken != null).firstOrNull;
      return MapEntry(entry, (
        entry: entry,
        added: first.added,
        taken: dated?.taken,
        offset: dated == null ? first.offset : dated.offset,
        ratio: notes.map((note) => note.ratio).nonNulls.firstOrNull,
        durationMs: notes.map((note) => note.durationMs).nonNulls.firstOrNull,
        live: notes.map((note) => note.live).nonNulls.firstOrNull,
        writer: first.writer,
      ));
    });
  }
}

/// A photo or video of a shared album
class SharedPhoto {
  final DrimeEntry entry;
  final DateTime taken;
  final Duration? offset;
  final Duration? duration;
  final DrimeEntry? motion;

  /// Who added it, as far as the notes say
  final int? writer;

  /// What they call themselves, for when they left the album
  final String? writerName;

  const SharedPhoto({
    required this.entry,
    required this.taken,
    this.offset,
    this.duration,
    this.motion,
    this.writer,
    this.writerName,
  });

  /// The time on the clock where it was taken, written as if it were UTC
  DateTime get clock {
    final there = offset == null ? taken.toLocal() : taken.toUtc().add(offset!);
    return DateTime.utc(there.year, there.month, there.day, there.hour, there.minute, there.second, there.millisecond);
  }

  static String _stem(DrimeEntry entry) {
    final name = SharedText.fileName(entry.name).toLowerCase();
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? name : name.substring(0, dot);
  }

  /// The photos in the folder, oldest first. Notes about anything else are ignored.
  static List<SharedPhoto> build(
    List<DrimeEntry> files,
    Map<int, SharedNote> notes, {
    Map<int?, String?> names = const {},
  }) {
    final media = files
        .where((file) => !file.isFolder && DrimeMedia.isMedia(file) && file.hash.isNotEmpty && !file.hash.contains('/'))
        .sortedById()
        .take(SharedNotes.maxItems)
        .toList();
    final videos = {
      for (final file in media)
        if (DrimeMedia.isVideo(file)) file.id: file,
    };
    final byStem = <String, DrimeEntry>{};
    for (final video in videos.values) {
      byStem.putIfAbsent(_stem(video), () => video);
    }
    // Live Photos: as the notes say, else a photo and a video of the same name
    final motions = <int, DrimeEntry>{};
    final used = <int>{};
    final pictures = media.where((file) => !videos.containsKey(file.id)).toList();
    for (final picture in pictures) {
      final motion = videos[notes[picture.id]?.live];
      if (motion != null && used.add(motion.id)) {
        motions[picture.id] = motion;
      }
    }
    for (final picture in pictures.where((picture) => notes[picture.id] == null)) {
      final motion = byStem[_stem(picture)];
      if (motion != null && notes[motion.id] == null && used.add(motion.id)) {
        motions[picture.id] = motion;
      }
    }
    return [
      for (final file in media)
        if (!used.contains(file.id))
          if (notes[file.id] case final note)
            SharedPhoto(
              entry: file,
              taken: note?.taken == null
                  ? file.capturedAt ??
                        file.lastModified ??
                        file.createdAt ??
                        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
                  : DateTime.fromMillisecondsSinceEpoch((note!.taken! * 1000).round(), isUtc: true),
              offset: note?.offset == null ? null : Duration(seconds: note!.offset!),
              duration: note?.durationMs == null || !videos.containsKey(file.id)
                  ? null
                  : Duration(milliseconds: note!.durationMs!),
              motion: motions[file.id],
              writer: note?.writer,
              writerName: names[note?.writer],
            ),
    ]..sort((a, b) {
      final order = a.taken.compareTo(b.taken);
      return order == 0 ? a.entry.id.compareTo(b.entry.id) : order;
    });
  }

  Map<String, Object?> toJson() => {
    'entry': entry.toJson(),
    'taken': taken.millisecondsSinceEpoch,
    'offset': offset?.inSeconds,
    'duration': duration?.inMilliseconds,
    'motion': motion?.toJson(),
    'writer': writer,
    'writerName': writerName,
  };

  factory SharedPhoto.fromJson(Map<String, dynamic> json) => SharedPhoto(
    entry: DrimeEntry.fromJson(json['entry'] as Map<String, dynamic>),
    taken: DateTime.fromMillisecondsSinceEpoch(json['taken'] as int, isUtc: true),
    offset: json['offset'] == null ? null : Duration(seconds: json['offset'] as int),
    duration: json['duration'] == null ? null : Duration(milliseconds: json['duration'] as int),
    motion: json['motion'] == null ? null : DrimeEntry.fromJson(json['motion'] as Map<String, dynamic>),
    writer: json['writer'] as int?,
    writerName: json['writerName'] as String?,
  );
}

extension on Iterable<DrimeEntry> {
  List<DrimeEntry> sortedById() => toList()..sort((a, b) => a.id.compareTo(b.id));
}

/// Text from other people, made safe to show and to use as a name
abstract final class SharedText {
  static final _bad = RegExp(r'[\u0000-\u001f\u007f-\u009f\u00ad\u2028\u2029\ufeff\ufffe\uffff]');
  static final _direction = RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]');

  /// One line without control or direction characters, at most 80 characters
  static String title(String raw, String fallback) {
    final clean = String.fromCharCodes(
      raw.runes.take(400),
    ).replaceAll(_direction, '').replaceAll(_bad, ' ').split(RegExp(r'\s+')).where((word) => word.isNotEmpty).join(' ');
    final short = String.fromCharCodes(clean.runes.take(80)).trim();
    return short.isEmpty ? fallback : short;
  }

  /// A folder name Drime and every phone accept
  static String folderName(String raw, String fallback) {
    final name = title(raw, '').replaceAll(RegExp(r'[/\\]'), '-').replaceFirst(RegExp(r'^\.+'), '').trim();
    return name.isEmpty ? fallback : name;
  }

  /// The name of a copy as the original had it: "IMG_1 (copy).HEIC" is "IMG_1.HEIC"
  static String fileName(String raw) {
    final clean = title(raw, 'Photo');
    final dot = clean.lastIndexOf('.');
    var stem = dot <= 0 ? clean : clean.substring(0, dot);
    final copy = RegExp(r' \(copy( \d+)?\)( \(\d+\))?$');
    while (stem.contains(copy) && stem.indexOf(copy) > 0) {
      stem = stem.replaceFirst(copy, '');
    }
    return dot <= 0 ? stem : '$stem${clean.substring(dot)}';
  }

  /// A single plausible e-mail address, else null. Drime decides whether it belongs to an account.
  static String? email(String raw) {
    final text = raw.trim();
    if (text.length > 254 ||
        !RegExp(r'^[^\s@,;<>"()\[\]\\:\u0000-\u001f\u007f-\uffff]{1,64}@[^\s@]+$').hasMatch(text)) {
      return null;
    }
    final [name, domain] = text.split('@');
    final label = RegExp(r'^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?$');
    final labels = domain.split('.');
    return labels.length >= 2 && labels.every(label.hasMatch) ? '$name@${domain.toLowerCase()}' : null;
  }
}

/// Who has which name in the folder of a shared album while photos are added to it. Drime puts a new file in the place of
/// one with the same name, also of somebody else's, and the one before is gone for good, without a stop in the trash.
/// The iPhone app goes by the same rules (`PhotoFile.nameInDrime`).
class AlbumNames {
  final Map<String, List<DrimeEntry>> _holders = {};

  AlbumNames(Iterable<DrimeEntry> files) {
    files.forEach(add);
  }

  /// A name only this content has: "IMG_1.jpg" is "IMG_1-0a1b2c3d.jpg". [mark]: the SHA-256 of the file, or its ID
  static String unique(String name, String mark) {
    final dot = name.lastIndexOf('.');
    final start = mark.length > 8 ? mark.substring(0, 8) : mark;
    return dot <= 0 ? '$name-$start' : '${name.substring(0, dot)}-$start${name.substring(dot)}';
  }

  /// ("IMG_1 (copy).jpg" is in the way of another copy of an IMG_1.jpg, which Drime would call the same)
  static String key(String name) => SharedText.fileName(name).toLowerCase();

  /// The files that one of this [name] could take the place of
  List<DrimeEntry> holders(String name) => List.of(_holders[key(name)] ?? const []);

  bool isFree(String name) => !_holders.containsKey(key(name));

  void add(DrimeEntry file) => (_holders[key(file.name)] ??= []).add(file);

  void renamed(DrimeEntry file, String name) {
    _holders[key(file.name)]?.remove(file);
    if (_holders[key(file.name)]?.isEmpty ?? false) {
      _holders.remove(key(file.name));
    }
    add(file.copyWith({'name': name}));
  }

  /// A file in the folder with this content that is the same photo
  DrimeEntry? same(String name, String? hash) => hash == null
      ? null
      : [...holders(name), ...holders(unique(name, hash))].where((file) => file.fileHash == hash).firstOrNull;
}

/// What the app does in the folder of a shared album, checked before it does it
abstract final class SharedSafety {
  /// What may go to Drime's trash when photos are taken out of a shared album: only files that are in that folder right
  /// now, never one of the library.
  static List<int> removable(Set<int> wanted, Set<int> inFolder, bool Function(int id) isInLibrary) =>
      wanted.intersection(inFolder).where((id) => !isInLibrary(id)).toList()..sort();

  /// Whether the copies Drime made are what was asked for: new files, one for each original, all in the [folder].
  /// `stray`: copies that are somewhere else
  static ({bool isRight, List<int> stray}) check(Set<int> sources, List<DrimeEntry> copies, int folder) {
    final made = copies.where((copy) => !sources.contains(copy.id)).toList();
    final isRight = made.isNotEmpty && made.length == sources.length && made.every((copy) => copy.parentId == folder);
    return (isRight: isRight, stray: isRight ? const [] : [for (final copy in made) copy.id]);
  }
}

double sharedSeconds(DateTime time) => max(time.millisecondsSinceEpoch, -4543999999000) / 1000;
