import 'dart:convert';
import 'dart:io';

/// What can be hidden in shared albums: somebody (Drime's number of the account), an album (of the folder), a photo (of
/// the file) or a comment
enum HiddenKind { person, album, photo, comment }

/// One entry of the list. [kind] is text, because a newer app may know others; those are kept as they are.
class HiddenEntry {
  final Map<String, dynamic> json;

  const HiddenEntry(this.json);

  HiddenEntry.of(HiddenKind kind, int id, {required bool isHidden, required double at, String? name})
    : json = {'kind': kind.name, 'id': id, 'hidden': isHidden, 'at': at, 'name': ?name};

  static HiddenEntry? read(Object? json) =>
      json is Map<String, dynamic> &&
          json['kind'] is String &&
          json['id'] is num &&
          json['hidden'] is bool &&
          json['at'] is num
      ? HiddenEntry(json)
      : null;

  String get kind => json['kind'] as String;
  int get id => (json['id'] as num).toInt();

  /// false: let in, or let in again
  bool get isHidden => json['hidden'] as bool;

  /// Seconds since 1970
  double get at => (json['at'] as num).toDouble();
  String? get name => json['name'] is String ? json['name'] as String : null;
}

/// Whom and what somebody does not want to see in shared albums, and which albums of others they let in
/// (`docs/devices-format.md` of the iPhone app, section 5; `GuardList` and `AlbumGuard` there). Drime knows no blocking, so
/// it is the app's own: it hides on all devices of the person, and nothing changes for the others.
class HiddenList {
  static const version = 1;
  static const maxBytes = 2 << 20;
  static const _prefix = 'shared-hidden-';

  final Map<(String, int), HiddenEntry> _entries;

  HiddenList([Iterable<HiddenEntry> entries = const []]) : _entries = {} {
    entries.forEach(_add);
  }

  static String fileName(String device) => '$_prefix$device.json';

  /// Also with the " (1)" Drime adds to a name that is taken
  static bool isFile(String name, {String? of}) =>
      name.startsWith(of == null ? _prefix : '$_prefix$of') && name.toLowerCase().endsWith('.json');

  /// null: not such a file
  static HiddenList? read(List<int> bytes) {
    try {
      final json = jsonDecode(utf8.decode(bytes));
      return json is Map && json['entries'] is List ? HiddenList.fromJson(json['entries'] as List) : null;
    } on FormatException {
      return null;
    }
  }

  HiddenList.fromJson(List entries) : this(entries.map(HiddenEntry.read).nonNulls);

  Map<String, Object?> toJson() => {
    'version': version,
    'entries': [for (final entry in _sorted) entry.json],
  };

  List<HiddenEntry> get _sorted =>
      _entries.values.toList()..sort((a, b) => a.kind == b.kind ? a.id.compareTo(b.id) : a.kind.compareTo(b.kind));

  /// The later one counts, at the same time the one that hides.
  void _add(HiddenEntry entry) {
    final before = _entries[(entry.kind, entry.id)];
    if (before == null || entry.at > before.at || entry.at == before.at && entry.isHidden && !before.isHidden) {
      _entries[(entry.kind, entry.id)] = entry;
    }
  }

  HiddenList merged(Iterable<HiddenList> others) =>
      HiddenList([..._entries.values, for (final other in others) ...other._entries.values]);

  /// With a time later than what it replaces, also when the clock of this phone is slow
  HiddenList changed(HiddenKind kind, int id, {required bool isHidden, required DateTime at, String? name}) {
    final before = _entries[(kind.name, id)];
    var time = at.millisecondsSinceEpoch / 1000;
    if (before != null && time <= before.at) {
      time = before.at + 0.001;
    }
    return HiddenList([
      ..._entries.values,
      HiddenEntry.of(kind, id, isHidden: isHidden, at: time, name: name ?? before?.name),
    ]);
  }

  bool isHidden(HiddenKind kind, int? id) => id != null && (_entries[(kind.name, id)]?.isHidden ?? false);

  /// Somebody said yes to it once.
  bool isLetIn(HiddenKind kind, int id) => _entries[(kind.name, id)]?.isHidden == false;

  /// What is hidden, the latest first
  List<HiddenEntry> get hidden =>
      _entries.values
          .where((entry) => entry.isHidden && HiddenKind.values.any((kind) => kind.name == entry.kind))
          .toList()
        ..sort((a, b) => b.at.compareTo(a.at));

  bool isSame(HiddenList other) => jsonEncode(toJson()) == jsonEncode(other.toJson());
}

/// The list as it is kept on this phone: never lost with an update, or somebody who is blocked would come back.
class HiddenStore {
  final File _file;
  final Directory _directory;
  int? _account;
  HiddenList list = HiddenList();

  /// Something in it that Drime was not told yet
  bool isUnsent = false;

  HiddenStore(this._directory) : _file = File('${_directory.path}/shared-hidden.json');

  /// What an account that signed out had not sent yet waits here for it, as the library's changes do (`kept-….json`).
  File _asideOf(int account) => File('${_directory.path}/kept-shared-hidden-$account.json');

  /// [known]: the albums of others that were on this phone before there was such a list. They were let in long ago.
  Future<void> begin(int account, Iterable<({int id, String name})> known, DateTime now) async {
    if (_account == account) {
      return;
    }
    _account = account;
    final kept = await _read(_file, account);
    list = kept?.list ?? HiddenList();
    isUnsent = kept?.isUnsent ?? false;
    if (kept == null) {
      for (final (:id, :name) in known) {
        list = list.changed(HiddenKind.album, id, isHidden: false, at: now, name: name);
        isUnsent = true;
      }
    }
    final aside = await _read(_asideOf(account), account);
    if (aside != null) {
      list = list.merged([aside.list]);
      isUnsent = true;
    }
    if (kept == null || aside != null) {
      await save();
    }
    if (aside != null) {
      await _asideOf(account).delete();
    }
  }

  /// null: there is none, it is of somebody else, or damaged (Drime has most of it as well)
  static Future<({HiddenList list, bool isUnsent})?> _read(File file, int account) async {
    if (!file.existsSync()) {
      return null;
    }
    try {
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return json['account'] == account
          ? (list: HiddenList.fromJson((json['list'] as Map)['entries'] as List), isUnsent: json['unsent'] == true)
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saving = Future.value();

  /// One after the other, with what is known when it is its turn
  Future<void> save() => _saving = _saving.catchError((_) {}).then((_) async {
    if (_account == null) {
      return;
    }
    final partial = File('${_file.path}.new');
    await partial.writeAsString(
      jsonEncode({'account': _account, 'list': list.toJson(), 'unsent': isUnsent}),
      flush: true,
    );
    await partial.rename(_file.path);
  });

  /// Somebody signs out. What Drime does not have yet is put aside for them, or a person they blocked would come back.
  Future<void> forget() async {
    final aside = _account == null || !isUnsent ? null : _asideOf(_account!);
    if (aside != null) {
      await save();
    }
    _account = null;
    list = HiddenList();
    isUnsent = false;
    await _saving.catchError((_) {});
    if (_file.existsSync()) {
      await (aside == null ? _file.delete() : _file.rename(aside.path));
    }
  }
}
