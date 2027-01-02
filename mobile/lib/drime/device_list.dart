import 'dart:convert';
import 'dart:math';

// The devices of one library in Drime and their folders: the rules that need neither the phone nor the network
// (`docs/devices-format.md` of the iPhone app, sections 2 and 3; there `DeviceList.swift` and `BackupLocation.swift`).

/// One device as "fotos-devices.json" has it. What this version doesn't know stays in [raw] and is written back.
class DeviceEntry {
  final Map<String, Object?> raw;

  DeviceEntry(this.raw);

  factory DeviceEntry.fresh(
    String id, {
    required String platform,
    required String name,
    required String model,
    required double now,
  }) => DeviceEntry({
    'deviceId': id,
    'platform': platform,
    'displayName': name,
    'model': model,
    'changedAt': now,
    'lastSeen': now,
  });

  static DeviceEntry? of(Object? json) => switch (json) {
    {'deviceId': final String id} when id.isNotEmpty => DeviceEntry(Map.of(json.cast<String, Object?>())),
    _ => null,
  };

  DeviceEntry copy() => DeviceEntry(Map.of(raw));

  String _text(String key) => raw[key] is String ? raw[key]! as String : '';
  int? _int(String key) => raw[key] is int ? raw[key]! as int : null;
  double _time(String key) => raw[key] is num ? (raw[key]! as num).toDouble() : 0;
  void _put(String key, Object? value) => value == null ? raw.remove(key) : raw[key] = value;

  String get id => _text('deviceId');
  String get platform => _text('platform');
  String get name => _text('displayName');
  set name(String value) => raw['displayName'] = value;
  String get model => _text('model');
  set model(String value) => raw['model'] = value;
  int? get folderId => _int('folderId');
  set folderId(int? value) => _put('folderId', value);

  /// From the top of the workspace: "Camera uploads/Pixel 8"
  String? get folderPath => raw['folderPath'] is String ? raw['folderPath']! as String : null;
  set folderPath(String? value) => _put('folderPath', value);

  /// Only for a folder that lies in another workspace than the file (backups from before "one workspace, one library")
  int? get workspace => _int('workspaceId');
  set workspace(int? value) => _put('workspaceId', value);
  double get claimedAt => _time('claimedAt');
  set claimedAt(double value) => raw['claimedAt'] = value;
  double get changedAt => _time('changedAt');
  set changedAt(double value) => raw['changedAt'] = value;
  double get lastSeen => _time('lastSeen');
  set lastSeen(double value) => raw['lastSeen'] = value;
  List<String> get replaces => [...?(raw['replaces'] is List ? raw['replaces']! as List : null)?.whereType<String>()];
  set replaces(List<String> value) => _put('replaces', value.isEmpty ? null : value);
  List<int> get earlierFolders => [
    ...?(raw['earlierFolders'] is List ? raw['earlierFolders']! as List : null)?.whereType<int>(),
  ];
  set earlierFolders(List<int> value) => _put('earlierFolders', value.isEmpty ? null : value);
  bool get hasFolder => folderId != null || (folderPath ?? '').isNotEmpty;

  /// No folder any more; the one there was stays known.
  void leaveFolder() {
    if (folderId case final folder? when !earlierFolders.contains(folder)) {
      earlierFolders = [...earlierFolders, folder];
    }
    for (final key in ['folderId', 'folderPath', 'workspaceId', 'claimedAt']) {
      raw.remove(key);
    }
  }

  void take(int folder, String path, {required double now}) {
    if (folderId != folder) {
      leaveFolder();
      claimedAt = now;
    }
    folderId = folder;
    folderPath = path;
    workspace = null;
    earlierFolders = [
      for (final id in earlierFolders)
        if (id != folder) id,
    ];
  }

  bool isSameAs(DeviceEntry other) => _canonical(raw) == _canonical(other.raw);

  static String _canonical(Object? json) => jsonEncode(DeviceList._sorted(json));
}

class DeviceList {
  static const file = 'fotos-devices.json';

  /// Also " (1)", which Drime may add to a name that is taken
  static bool isFile(String name) {
    final lower = name.toLowerCase();
    return lower == file || lower.startsWith('fotos-devices (') && lower.endsWith(').json');
  }

  final Map<String, Object?> _top = {'version': 1};
  final List<DeviceEntry> devices = [];

  /// Entries this version can't make sense of: written back as they are
  final List<Object?> _odd = [];

  DeviceList();

  /// null: not such a file
  static DeviceList? read(Object? json) {
    if (json is! Map<String, dynamic> || json['devices'] is! List) {
      return null;
    }
    final list = DeviceList();
    list._top
      ..clear()
      ..addAll(json)
      ..remove('devices');
    for (final value in json['devices'] as List) {
      if (DeviceEntry.of(value) case final entry?) {
        list.add(entry);
      } else {
        list._odd.add(value);
      }
    }
    return list;
  }

  Map<String, dynamic> toJson() => {
    ..._top,
    'devices': [for (final device in devices) device.raw, ..._odd],
  };

  static Object? _sorted(Object? json) => switch (json) {
    final Map<dynamic, dynamic> map => {
      for (final key in map.keys.cast<String>().toList()..sort()) key: _sorted(map[key]),
    },
    final List<dynamic> list => list.map(_sorted).toList(),
    _ => json,
  };

  DeviceEntry? operator [](String? id) => devices.where((device) => device.id == id).firstOrNull;

  /// Of two entries of one device the later counts.
  void add(DeviceEntry entry) {
    final at = devices.indexWhere((device) => device.id == entry.id);
    if (at < 0) {
      devices
        ..add(entry)
        ..sort((a, b) => a.id.compareTo(b.id));
    } else if (entry.changedAt > devices[at].changedAt) {
      devices[at] = entry;
    }
  }

  void addAll(DeviceList other) {
    other._top.forEach((key, value) => _top.putIfAbsent(key, () => value));
    other.devices.forEach(add);
    final known = {for (final value in _odd) jsonEncode(_sorted(value))};
    _odd.addAll(other._odd.where((value) => known.add(jsonEncode(_sorted(value)))));
  }

  // Whose folder is it

  static bool isSameFolder(DeviceEntry a, DeviceEntry b) {
    if ((a.folderId, b.folderId) case (final x?, final y?)) {
      return x == y;
    }
    final (x, y) = (a.folderPath ?? '', b.folderPath ?? '');
    return a.workspace == b.workspace && x.isNotEmpty && x.toLowerCase() == y.toLowerCase();
  }

  static DeviceEntry? _owner(List<DeviceEntry> all) {
    // took the place of the other one (if both say so, who said it later)
    bool isGone(DeviceEntry entry) => all.any(
      (other) =>
          other.id != entry.id &&
          other.replaces.contains(entry.id) &&
          !(entry.replaces.contains(other.id) && entry.claimedAt > other.claimedAt),
    );
    final left = all.where((entry) => !isGone(entry)).toList();
    final among = left.isEmpty ? all : left;
    return among.isEmpty
        ? null
        : among.reduce((a, b) {
            final order = a.claimedAt.compareTo(b.claimedAt);
            return (order == 0 ? a.id.compareTo(b.id) : order) <= 0 ? a : b;
          });
  }

  /// The device the folder of this entry belongs to: itself, if nobody else wants it
  DeviceEntry? ownerOf(DeviceEntry entry) => !entry.hasFolder
      ? null
      : _owner([
          for (final other in devices)
            if (other.id != entry.id && other.hasFolder && isSameFolder(other, entry)) other,
          entry,
        ]);

  /// Who has this folder, if anybody
  DeviceEntry? ownerOfFolder(int id, String path) {
    final folder = DeviceEntry({'folderId': id, 'folderPath': path});
    return _owner([
      for (final device in devices)
        if (device.hasFolder && isSameFolder(device, folder)) device,
    ]);
  }

  /// The name of a device's own folder in "Camera uploads" ([root]): what the device is called until its owner names it,
  /// so that the two don't read as two things (the folder may be one Drime's app made). null for any other path.
  static String? nameOfFolder(String path, String root) => switch (path.split('/')) {
    [final top, final name] when top == root && name.isNotEmpty => name,
    _ => null,
  };

  /// A name nobody has: "Pixel 8", "Pixel 8 (2)" …
  static String free(String wanted, Iterable<String> taken) {
    final names = {for (final name in taken) name.toLowerCase()};
    var free = wanted;
    for (var n = 2; names.contains(free.toLowerCase()); n++) {
      free = '$wanted ($n)';
    }
    return free;
  }
}

/// Which device's folder a file lies in, by its path in the listing (`DrimeItem.folder`)
class DeviceFolders {
  /// Deepest first
  final List<({String device, String folder, bool isMine})> places;

  DeviceFolders(Iterable<({String device, String folder, bool isMine})> places)
    : places = places.where((place) => place.folder.isNotEmpty).toList()
        ..sort((a, b) => b.folder.length - a.folder.length);

  static bool holds(String folder, String path) => path == folder || path.startsWith('$folder/');

  ({String device, String folder, bool isMine})? place(String path) =>
      places.where((place) => holds(place.folder, path)).firstOrNull;
}

/// A folder that backups go or went to. Drime's ID counts: renamed or moved there, it stays the same folder.
class BackupLocation {
  final int id;

  /// From the top of the workspace ("My Photos/Phone"), as last seen
  final String path;

  /// 0: the personal one
  final int workspace;
  final String? workspaceName;

  const BackupLocation({required this.id, required this.path, this.workspace = 0, this.workspaceName});

  static BackupLocation? of(Object? json) {
    if (json is! Map) {
      return null;
    }
    final (id, path, workspace, name) = (json['id'], json['path'], json['workspace'], json['workspaceName']);
    return id is! int || id <= 0
        ? null
        : BackupLocation(
            id: id,
            path: path is String ? path : '',
            workspace: workspace is int ? workspace : 0,
            workspaceName: name is String ? name : null,
          );
  }

  static List<BackupLocation> list(Object? json) => json is List ? json.map(of).nonNulls.toList() : const [];

  Map<String, Object?> toJson() => {
    'id': id,
    'path': path,
    if (workspace != 0) 'workspace': workspace,
    'workspaceName': ?workspaceName,
  };

  BackupLocation at(String path) =>
      BackupLocation(id: id, path: path, workspace: workspace, workspaceName: workspaceName);
}

/// How new files are sorted into the backup folder. Only new ones: nothing in Drime is moved.
enum BackupFolders {
  /// Into a folder named after the phone's album
  album,

  /// Into year and month folders ("2026/09"), as Drime's own app does it
  month,

  /// Directly into the backup folder
  none;

  static BackupFolders? of(Object? name) => values.where((order) => order.name == name).firstOrNull;
}

/// `root`: "Camera uploads", the folder Drime's own app makes for backups (the same English name in every language)
abstract final class LocationRules {
  /// Every folder any device ever backed up to: they stay part of the library
  static const file = 'drime-photos-folders.json';
  static bool isFile(String name) => name == file || name == '.$file';

  /// Both lists together, one entry per folder. The later list knows the newer path.
  static List<BackupLocation> union(Iterable<BackupLocation> a, Iterable<BackupLocation> b) =>
      {for (final place in a) place.id: place, for (final place in b) place.id: place}.values.toList()
        ..sort((a, b) => a.id.compareTo(b.id));

  /// The path as the listing has it: below "Camera uploads" without that name, elsewhere from the top of the workspace
  static String shown(List<String> names, String root) => (names.first == root ? names.skip(1) : names).join('/');

  /// Folders that Drime's own app makes when it sorts by month
  static bool isYear(String name) => RegExp(r'^(19|20)\d\d$').hasMatch(name);

  static bool sortedByMonth(Iterable<String> folders) => folders.any(isYear);

  /// The folders below the backup folder that a new file goes into. [taken]: when it was taken, on this phone's clock
  static List<String> below(BackupFolders order, {required String album, required DateTime taken}) => switch (order) {
    BackupFolders.album => [if (folderName(album) case final name when name.isNotEmpty) name],
    BackupFolders.month => ['${taken.year}', '${taken.month}'.padLeft(2, '0')],
    BackupFolders.none => const [],
  };

  /// A typed path as folder names; null if it can't be one
  static List<String>? typed(String text) {
    final parts = [
      for (final part in text.replaceAll(r'\', '/').split('/'))
        if (part.trim() case final name when name.isNotEmpty) name,
    ];
    return parts.isEmpty || parts.length > 20 || parts.any((name) => name.startsWith('.') || name.length > 120)
        ? null
        : parts;
  }

  /// The one with this name: written exactly like it, else without regard to capitals
  static T? match<T>(String name, Iterable<T> all, String Function(T) nameOf) =>
      all.where((one) => nameOf(one) == name).firstOrNull ??
      all.where((one) => nameOf(one).toLowerCase() == name.toLowerCase()).firstOrNull;

  /// The top of the Drive and "Camera uploads" itself hold more than one device's photos.
  static bool isNowhere(List<String> names, String root) => names.isEmpty || names.length == 1 && names.single == root;

  /// Directly in "Camera uploads", where the folder of a device is known by its name
  static bool isDeviceFolder(List<String> names, String root) => names.length == 2 && names.first == root;

  /// A title as a folder name in Drime
  static String folderName(String title) {
    final name = title.replaceAll(RegExp(r'[/\\]'), '-').trim().replaceFirst(RegExp(r'^\.+'), '');
    return name.substring(0, min(120, name.length));
  }
}
