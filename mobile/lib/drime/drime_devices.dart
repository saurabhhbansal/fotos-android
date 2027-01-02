import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:immich_mobile/drime/device_list.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_records.dart';

/// A folder of the library with its path as the listing names it
typedef LibraryFolder = ({DrimeEntry entry, String path});

/// What the library can be narrowed to: a device, or a folder in "Camera uploads" no device has claimed (its ID starts
/// with a slash)
typedef DeviceChoice = ({String id, String name, String folder, bool isMine});

/// The devices that share this library in Drime, which folder belongs to whom, and where the photos of this phone go
/// (`docs/devices-format.md` of the iPhone app; there `Devices.swift` and `BackupPlace.swift`). Every device changes only
/// its own entry in "fotos-devices.json". A folder is taken with the first file this phone sends, and never silently one
/// that is there already.
class DrimeDevices {
  final DrimeApi api;

  /// "Camera uploads"
  final String root;

  /// What this phone calls itself. Earlier versions named its folder like that.
  final String defaultName;
  final String model;
  final Future<String?> Function()? _phoneId;
  final DateTime Function() _now;
  final File _file;

  /// Whether the backup of this phone put something into this folder of the listing, before devices were told apart
  Future<bool> Function(String folder)? wasUsed;

  /// Done before this phone makes its folder in "Camera uploads" (`DrimeLibrary._mark`)
  Future<void> Function(DrimeEntry top, List<DrimeEntry> children)? beforeFolder;

  /// How the last listing named a folder
  String? Function(int folder)? pathOf;

  /// Reading and writing the lists must not overlap.
  Future<T> Function<T>(Future<T> Function() work)? oneByOne;

  String? _id;

  /// The ID could not be made from what Android says: it is a random one, which only this installation knows
  bool _isRandomId = false;
  int? _account;
  String? _name;

  /// The person has answered the question about the backup: before that nothing about this phone is written to Drime.
  bool _isAsked = false;

  /// It was looked at whether the folder used by an earlier version is this phone's.
  bool _isSettled = true;

  /// The name of this phone's folder in "Camera uploads"; empty: there is none yet
  String _folder = '';

  /// Another folder the person chose. null: the one in "Camera uploads"
  BackupLocation? _chosen;

  /// null: nobody chose, albums
  BackupFolders? _sort;

  /// The folder this phone got has not been looked at for month folders yet, see [sortIn]
  bool _isSortToFind = false;

  /// Every folder a backup ever went to, of all devices: they stay part of the library.
  List<BackupLocation> _known = const [];
  String? _libraryName;

  /// The devices as of the last look at Drime, with this phone's own entry as it should be there
  DeviceList list = DeviceList();

  /// Folders in "Camera uploads" no device has claimed: made by Drime's app, an older version or by hand
  List<String> loose = const [];

  LibraryFolder? _base;
  bool _isMissing = false;
  Future<LibraryFolder>? _claiming;

  /// Counts what makes answers on their way worthless: another account, library or folder
  int _turn = 0;

  DrimeDevices(
    this.api, {
    required this.root,
    required this.defaultName,
    required this.model,
    required Directory directory,
    this._phoneId,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _file = File('${directory.path}/devices.json');

  // This phone

  String get id => _id!;

  /// What the owner named this phone, else what its folder is called
  String get name => _name ?? DeviceList.nameOfFolder(_chosen?.path ?? '$root/$_folder', root) ?? defaultName;
  DeviceEntry? get mine => list[_id];
  List<DeviceEntry> get others => list.devices.where((device) => device.id != _id).toList();
  bool get isAsked => _isAsked;

  /// The workspace everything of this library is in; 0: the personal one
  int get library => api.workspace;
  String? get libraryName => library == 0 ? null : _libraryName;

  /// This phone has a folder in Drime, and it is the one its photos go to.
  bool get isClaimed => switch (mine?.folderId) {
    null => false,
    final folder => _chosen == null ? _folder.isNotEmpty : _chosen!.id == folder,
  };

  /// Somebody else was here before, and this phone is new to the library: its backup starts switched off.
  bool get isFurther => !(mine?.hasFolder ?? false) && !(others.isEmpty && loose.isEmpty);

  /// The chosen folder is no longer in Drime. Nothing is sent then: another one would not be what the person asked for.
  bool get isMissing => _chosen != null && _isMissing;

  /// Where the photos of this phone go, or will go, for people: from the top of the workspace
  String get path => _chosen?.path ?? '$root/${_folder.isEmpty ? proposed : _folder}';

  /// What the folder will be called that is made with the first upload
  String get proposed => DeviceList.free(_folderName, _taken(loose));

  String get _folderName {
    final name = LocationRules.folderName(this.name);
    return name.isEmpty ? 'Android' : name;
  }

  Iterable<String> _taken(Iterable<String> there) => [
    ...there,
    for (final device in others)
      if (device.folderPath?.split('/') case [final top, final name] when top == root) name,
  ];

  double get _time => _now().millisecondsSinceEpoch / 1000;

  // On this phone

  /// [account]: whose library is on this phone. Without a file of an earlier start, and with a library, this is an update
  /// from a version that knew no devices.
  Future<void> load(int? account) async {
    Map<String, dynamic>? json;
    try {
      json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
    } on FileSystemException {
      json = null;
    } catch (_) {
      // damaged. Drime has the list, and this phone finds its own entry there again.
      await _file.rename('${_file.path}.bad');
    }
    final phone = await _phoneId?.call().catchError((_) => null);
    final stored = json?['id'] as String?;
    _isRandomId = json?['isRandomId'] == true;
    if (stored != null && !_isRandomId && phone != null && phone != stored) {
      // the files came along to another phone: that is another device
      json = const {};
    }
    _id = json?['id'] as String? ?? phone;
    if (_id == null) {
      _id = _random();
      _isRandomId = true;
    }
    if (json == null && account != null) {
      _account = account;
      _isAsked = true;
      _isSettled = false;
      _folder = LocationRules.folderName(defaultName);
      return;
    }
    json ??= const {};
    _sort = BackupFolders.of(json['sort']);
    // (a phone that knows nothing yet looks at the folder it gets; an update keeps to albums)
    _isSortToFind = json.isEmpty || json['isSortToFind'] == true;
    _account = json['account'] as int?;
    _name = json['name'] as String?;
    _isAsked = json['isAsked'] == true;
    _isSettled = json['isSettled'] != false;
    _folder = json['folder'] as String? ?? '';
    _chosen = BackupLocation.of(json['chosen']);
    _known = BackupLocation.list(json['known']);
    api.workspace = json['library'] as int? ?? 0;
    _libraryName = json['libraryName'] as String?;
    list = DeviceList.read(json['list']) ?? DeviceList();
    loose = [...?(json['loose'] as List?)?.cast<String>()];
  }

  /// A UUID
  static String _random() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = bytes[6] & 0x0f | 0x40;
    bytes[8] = bytes[8] & 0x3f | 0x80;
    final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return [
      hex.substring(0, 8),
      hex.substring(8, 12),
      hex.substring(12, 16),
      hex.substring(16, 20),
      hex.substring(20),
    ].join('-');
  }

  Future<void> _saving = Future.value();

  Future<void> save() {
    final json = jsonEncode({
      'version': 1,
      'id': _id,
      'isRandomId': _isRandomId,
      'account': _account,
      'name': _name,
      'isAsked': _isAsked,
      'isSettled': _isSettled,
      'folder': _folder,
      'chosen': _chosen?.toJson(),
      'known': [for (final place in _known) place.toJson()],
      'library': library,
      'libraryName': _libraryName,
      'list': list.toJson(),
      'loose': loose,
      'sort': _sort?.name,
      'isSortToFind': _isSortToFind,
    });
    return _saving = _saving.catchError((_) {}, test: (error) => error is FileSystemException).then((_) async {
      final partial = File('${_file.path}.new');
      await partial.writeAsString(json, flush: true);
      await partial.rename(_file.path);
    });
  }

  /// Signed in, on a phone without a library
  Future<void> signedIn(int account) {
    if (_account != account) {
      // the IDs mean nothing in another account
      _chosen = null;
      _known = const [];
      _sort = null;
      _isSortToFind = true;
    }
    _account = account;
    _startOver();
    return save();
  }

  /// Whose library it is was not known.
  Future<void> isOf(int account) async {
    if (_account == null) {
      _account = account;
      await save();
    }
  }

  /// Signed out: the devices of that library are none of the next one. Who this phone is stays, and so does every folder
  /// a backup went to, until somebody else signs in.
  Future<void> signedOut() {
    _startOver();
    return save();
  }

  void _startOver() {
    _isAsked = false;
    _libraryName = null;
    api.workspace = 0;
    _forgetLibrary();
  }

  void _forgetLibrary() {
    _turn++;
    _claiming = null;
    // (this phone's own folder is found again by its entry in Drime)
    _folder = '';
    _isSettled = true;
    list = DeviceList();
    loose = const [];
    _base = null;
    _isMissing = false;
  }

  /// Only for a phone that knows nothing of any library yet: with another one, everything it knows would be wrong.
  Future<void> chooseLibrary(DrimeWorkspace? space) {
    api.workspace = space?.id ?? 0;
    _libraryName = space?.name;
    if (_chosen case final chosen? when chosen.workspace != library) {
      _chosen = null;
    }
    _forgetLibrary();
    return save();
  }

  // What people decide

  Future<void> rename(String text) async {
    final name = text.trim();
    if (name.isEmpty || name == this.name) {
      return;
    }
    _name = String.fromCharCodes(name.runes.take(60));
    if (mine?.copy() case final me?) {
      me.name = this.name;
      _change(me);
    }
    await save();
  }

  /// The question about the backup was answered.
  Future<void> answered() {
    _isAsked = true;
    return save();
  }

  /// The other device whose folder this is
  DeviceEntry? otherIn(int folder, List<String> names) {
    final owner = list.ownerOfFolder(folder, names.join('/'));
    return owner?.id == _id ? null : owner;
  }

  /// This phone goes on in this folder. Nothing is moved. [replaces]: the person said that it takes the place of the
  /// device whose folder it is.
  Future<void> choose(int folder, List<String> names, {bool replaces = false}) async {
    if (LocationRules.isNowhere(names, root)) {
      throw const DrimeException(400, 'Each device has its own folder in here. Open one, or make a new one.');
    }
    if (otherIn(folder, names) case final other?) {
      if (!replaces) {
        throw DrimeException(409, 'This is the folder of “${other.name}”.');
      }
      final me = _myEntry();
      if (!me.replaces.contains(other.id)) {
        me.replaces = [...me.replaces, other.id];
      }
      _change(me);
    }
    if (LocationRules.isDeviceFolder(names, root)) {
      _chosen = null;
      _folder = names.last;
    } else {
      final chosen = _location(folder, names.join('/'));
      _chosen = chosen;
      _known = LocationRules.union(_known, [chosen]);
    }
    await _picked();
  }

  /// This phone's own folder in "Camera uploads": the one it had before, if that is still free, else a new one
  Future<void> chooseOwn() async {
    if (_chosen == null && isClaimed) {
      return;
    }
    final turn = _turn;
    final had = mine?.earlierFolders ?? const [];
    final top = had.isEmpty ? null : await api.findFolder(root, null);
    final there = top == null ? const <DrimeEntry>[] : await api.children(top, type: 'folder');
    _check(turn);
    _chosen = null;
    _folder =
        there
            .where((entry) => had.contains(entry.id) && list.ownerOfFolder(entry.id, _pathIn(entry)) == null)
            .lastOrNull
            ?.name ??
        '';
    await _picked();
  }

  /// It is this phone's with the first upload.
  Future<void> _picked() {
    _turn++;
    _claiming = null;
    _base = null;
    _isMissing = false;
    _isSettled = true;
    _isSortToFind = true;
    if (mine?.copy() case final me? when me.hasFolder) {
      final isSame = _chosen == null
          ? me.folderPath?.toLowerCase() == '$root/$_folder'.toLowerCase()
          : me.folderId == _chosen!.id;
      if (!isSame) {
        me.leaveFolder();
        _change(me);
      }
    }
    return save();
  }

  BackupLocation _location(int folder, String path) =>
      BackupLocation(id: folder, path: path, workspace: library, workspaceName: libraryName);

  DeviceEntry _myEntry() =>
      mine?.copy() ?? DeviceEntry.fresh(id, platform: 'android', name: name, model: model, now: _time);

  /// This phone's entry, with the time that lets it win over the one before
  void _change(DeviceEntry entry) {
    // the name may follow a folder that has just changed
    if (entry.id == _id) {
      entry.name = name;
    }
    entry.changedAt = max(_time, (list[entry.id]?.changedAt ?? 0) + 0.001);
    list.add(entry);
  }

  // How new files are sorted

  BackupFolders get sort => _sort ?? BackupFolders.album;

  Future<void> sortInto(BackupFolders sort) {
    _sort = sort;
    _isSortToFind = false;
    return save();
  }

  /// How the files that go into [folder] are sorted. A folder that was just taken is looked at once: one that is sorted
  /// by month already goes on like that.
  Future<BackupFolders> sortIn(DrimeEntry folder) async {
    if (_isSortToFind) {
      final turn = _turn;
      final inside = await api.children(folder, type: 'folder');
      _check(turn);
      // (the person may have chosen meanwhile)
      if (_isSortToFind) {
        if (LocationRules.sortedByMonth([for (final entry in inside.where((entry) => entry.isFolder)) entry.name])) {
          _sort = BackupFolders.month;
        }
        _isSortToFind = false;
        await save();
      }
    }
    return sort;
  }

  // Whose files lie where

  String _pathIn(DrimeEntry folder) => '$root/${folder.name}';

  String? _shown(DeviceEntry device) {
    if (device.folderId case final folder?) {
      if (pathOf?.call(folder) case final path?) {
        return path;
      }
    }
    final path = device.folderPath ?? '';
    return path.isEmpty ? null : LocationRules.shown(path.split('/'), root);
  }

  DeviceFolders get folders => DeviceFolders([
    for (final device in list.devices)
      if (device.hasFolder && (device.workspace ?? library) == library && list.ownerOf(device)?.id == device.id)
        if (_shown(device) case final folder?) (device: device.id, folder: folder, isMine: device.id == _id),
  ]);

  /// This phone's folder as the listing names it; null: it has none
  String? get ownFolder => isClaimed ? _shown(mine!) : null;

  List<DeviceChoice> get choices {
    final found = <DeviceChoice>[
      for (final (:device, :folder, :isMine) in folders.places)
        (id: device, name: _titleOf(list[device]!, folder), folder: folder, isMine: isMine),
    ];
    final taken = {for (final choice in found) choice.folder.toLowerCase()};
    found.addAll([
      for (final folder in loose)
        if (!taken.contains(folder.toLowerCase())) (id: '/$folder', name: folder, folder: folder, isMine: false),
    ]);
    bool isTwice(DeviceChoice choice) => found.where((other) => other.name == choice.name).length > 1;
    return [
      for (final choice in found)
        isTwice(choice) && choice.name != choice.folder
            ? (id: choice.id, name: '${choice.name} (${choice.folder})', folder: choice.folder, isMine: choice.isMine)
            : choice,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  static String _titleOf(DeviceEntry device, String folder) => device.name.isEmpty ? folder : device.name;

  /// Which of [choices] a file in this folder belongs to
  static DeviceChoice? choiceOf(String folder, List<DeviceChoice> choices) {
    DeviceChoice? best;
    for (final choice in choices) {
      if (DeviceFolders.holds(choice.folder, folder) && choice.folder.length > (best?.folder.length ?? -1)) {
        best = choice;
      }
    }
    return best;
  }

  // Drime

  void _check(int turn) {
    if (turn != _turn) {
      throw const DrimeException(0, 'The sign-in or the backup folder has just changed.');
    }
  }

  /// Before the question about the backup: who else is there. Writes nothing.
  Future<void> look() async {
    final turn = _turn;
    final top = await api.findFolder(root, null);
    final children = top == null ? const <DrimeEntry>[] : await api.children(top);
    _check(turn);
    if (top == null) {
      list = DeviceList();
      loose = const [];
    } else {
      await _gather(children, turn);
      _settle(children.where((entry) => entry.isFolder).toList(), isLooking: true);
    }
    await save();
  }

  /// Reads what the other devices say, sorts out which folder is this phone's, and writes its entry if that is news.
  /// [children]: what lies in "Camera uploads" now
  Future<void> meet(DrimeEntry top, List<DrimeEntry> children, {bool isWriting = true}) async {
    final turn = _turn;
    final there = await _gather(children, turn);
    final folders = children.where((entry) => entry.isFolder).toList();
    if (!_isAsked) {
      _settle(folders, isLooking: true);
      return save();
    }
    await _settleOld(folders);
    _check(turn);
    _settle(folders);
    await _openChosen();
    _check(turn);
    await save();
    if (isWriting && !there.isIncomplete && (there.changedAt != mine?.changedAt || there.copies.length > 1)) {
      try {
        await DrimeKeptFile(api, DeviceList.file, DeviceList.isFile).write(list.toJson(), top, there.copies);
      } on DrimeException {
        // a backup never waits for this: what could not be written is news again next time
      }
    }
  }

  /// `changedAt`: of this phone's entry in Drime. `isIncomplete`: a copy could not be loaded now. Nothing is written then,
  /// for it may say something this phone doesn't know.
  Future<({List<DrimeCopy> copies, double? changedAt, bool isIncomplete})> _gather(
    List<DrimeEntry> children,
    int turn,
  ) async {
    final found = DeviceList();
    final copies = <DrimeCopy>[];
    var isBroken = false;
    var isIncomplete = false;
    for (final entry in children) {
      if (entry.isFolder || !DeviceList.isFile(entry.name)) {
        continue;
      }
      try {
        final json = entry.size < 1 << 20 ? await DrimeKeptFile.load(api, entry) : null;
        final copy = DeviceList.read(json);
        if (copy == null) {
          isBroken = true;
        } else {
          found.addAll(copy);
          copies.add((id: entry.id, json: copy.toJson(), written: 0));
        }
      } on DrimeException catch (error) {
        if (error.status != 404) {
          // it must not keep the backup from running
          isBroken = isIncomplete = true;
        }
        // (listed, but its content is gone)
      }
    }
    _check(turn);
    final changedAt = found[_id]?.changedAt;
    // own changes that did not get there yet; if one copy can't be understood, also what is known of the others
    if (isBroken) {
      found.addAll(list);
    } else if (mine case final me?) {
      found.add(me);
    }
    list = found;
    final claimed = {for (final device in found.devices) ?device.folderId};
    final names = {
      for (final device in found.devices)
        if (device.folderId == null) ?device.folderPath?.toLowerCase(),
    };
    loose = [
      for (final entry in children)
        if (entry.isFolder &&
            !LocationRules.isYear(entry.name) &&
            !claimed.contains(entry.id) &&
            !names.contains(_pathIn(entry).toLowerCase()))
          entry.name,
    ]..sort();
    return (copies: copies, changedAt: changedAt, isIncomplete: isIncomplete);
  }

  /// The first time since devices are told apart: is the folder this phone has used until now really its own?
  Future<void> _settleOld(List<DrimeEntry> folders) async {
    if (_isSettled) {
      return;
    }
    if (_folder.isNotEmpty && !(mine?.hasFolder ?? false)) {
      final there = LocationRules.match(_folder, folders, (entry) => entry.name);
      final isUsed = there != null && (await wasUsed?.call(there.name) ?? false);
      if (isUsed) {
        final me = _myEntry();
        if (list.ownerOfFolder(there.id, _pathIn(there)) == null) {
          me.take(there.id, _pathIn(there), now: _time);
        } else {
          me.earlierFolders = {...me.earlierFolders, there.id}.toList();
          _folder = '';
        }
        _change(me);
      } else {
        // nothing of this phone is in it, or there is none: a folder is made with the next upload
        _folder = '';
      }
    }
    _isSettled = true;
  }

  /// [isLooking]: only finds this phone's folder again, changes nothing about it
  void _settle(List<DrimeEntry> folders, {bool isLooking = false}) {
    final before = mine;
    final me = _myEntry();
    if (me.hasFolder && _chosen == null && me.folderId != null) {
      final there = folders.where((entry) => entry.id == me.folderId).firstOrNull;
      final names = (me.folderPath ?? '').split('/');
      if (there == null && !LocationRules.isDeviceFolder(names, root) && !LocationRules.isNowhere(names, root)) {
        // the app was installed again: the folder the person had chosen
        _chosen = _location(me.folderId!, me.folderPath!);
        _known = LocationRules.union(_known, [_chosen!]);
      }
    }
    if (isLooking) {
      if (_chosen == null) {
        _folder = folders.where((entry) => entry.id == me.folderId).firstOrNull?.name ?? _folder;
      }
      return;
    }
    me
      ..name = name
      ..model = model;
    if (me.hasFolder && list.ownerOf(me)?.id != _id) {
      // the folder belongs to another device, this one gets its own
      me.leaveFolder();
      if (_chosen == null) {
        _folder = '';
      }
    }
    if (_chosen == null) {
      _base = null;
      if (me.folderId case final folder?) {
        final there = folders.where((entry) => entry.id == folder).firstOrNull;
        if (there == null) {
          // deleted or moved in Drime: a new one of that name is made with the next upload
          me.leaveFolder();
        } else {
          // (it may have another name now)
          _folder = there.name;
          me.folderPath = _pathIn(there);
          _base = (entry: there, path: there.name);
        }
      }
    }
    if (_time - me.lastSeen > 86400) {
      me.lastSeen = _time;
    }
    if (before == null || !me.isSameAs(before)) {
      _change(me);
    }
    if (me.folderPath?.split('/') case final names? when LocationRules.isDeviceFolder(names, root)) {
      loose = loose.where((name) => name != names.last).toList();
    }
  }

  Future<void> _openChosen() async {
    final chosen = _chosen;
    if (chosen == null) {
      _isMissing = false;
      return;
    }
    final turn = _turn;
    final found = await locate(chosen.id);
    _check(turn);
    _isMissing = found == null;
    _base = found?.folder;
    if (found != null && found.names.join('/') != chosen.path) {
      _moved(chosen.id, found.names.join('/'));
    }
  }

  /// Renamed or moved in Drime
  void _moved(int folder, String path) {
    if (_chosen?.id == folder) {
      _chosen = _chosen!.at(path);
    }
    _known = [for (final place in _known) place.id == folder ? place.at(path) : place];
    if (mine?.copy() case final me? when me.folderId == folder && me.folderPath != path) {
      me.folderPath = path;
      _change(me);
    }
  }

  /// A folder by its ID, as it is in Drime now. null: deleted, or in a folder that was (the trash still knows its ID)
  Future<({LibraryFolder folder, List<String> names})?> locate(int id) async {
    Future<DrimeEntry?> entry(int id) async {
      try {
        return await api.entry(id);
      } on DrimeException catch (error) {
        if (error.status == 404 || error.status == 403) {
          return null;
        }
        rethrow;
      }
    }

    final leaf = await entry(id);
    if (leaf == null || !leaf.isFolder) {
      return null;
    }
    var current = leaf;
    final names = [leaf.name];
    while (names.length <= 40) {
      final above = current.parentId;
      final parent = above == null ? null : await entry(above);
      if (above != null && parent == null) {
        return null;
      }
      final there = await api.children(parent, type: 'folder', query: parent == null ? current.name : null);
      if (!there.any((entry) => entry.id == current.id)) {
        return null;
      }
      if (parent == null) {
        return (folder: (entry: leaf, path: LocationRules.shown(names, root)), names: names);
      }
      names.insert(0, parent.name);
      current = parent;
    }
    return null;
  }

  /// The folder for a file of this phone: makes sure there is one, and that it is nobody else's.
  Future<LibraryFolder> claim() {
    if (_base case final base? when isClaimed) {
      return Future.value(base);
    }
    if (_claiming case final claiming?) {
      return claiming;
    }
    late final Future<LibraryFolder> claiming;
    claiming = oneByOne!(_claim).whenComplete(() {
      if (identical(_claiming, claiming)) {
        _claiming = null;
      }
    });
    return _claiming = claiming;
  }

  Future<LibraryFolder> _claim() async {
    final turn = _turn;
    final top = await api.folder(root, null);
    final children = await api.children(top);
    _check(turn);
    _isAsked = true;
    await meet(top, children, isWriting: false);
    _check(turn);
    if (_base case final base? when isClaimed) {
      return base;
    }
    final me = _myEntry();
    final LibraryFolder base;
    if (_chosen case final chosen?) {
      final there = _base;
      if (_isMissing || there == null) {
        throw const DrimeException(
          DrimeException.folderIsGone,
          'The backup folder is no longer in Drime. Choose another one on the Backup page.',
        );
      }
      final owner = list.ownerOfFolder(chosen.id, chosen.path);
      if (owner != null && owner.id != id && !me.replaces.contains(owner.id)) {
        // both chose it: this phone gets a folder of its own in there
        final taken = [for (final entry in await api.children(there.entry, type: 'folder')) entry.name];
        final own = await api.createFolder(DeviceList.free(_folderName, taken), there.entry);
        _check(turn);
        final place = _location(own.id, '${chosen.path}/${own.name}');
        _chosen = place;
        _known = LocationRules.union(_known, [place]);
        base = (entry: own, path: '${there.path}/${own.name}');
        me.take(own.id, place.path, now: _time);
      } else {
        base = there;
        me.take(chosen.id, chosen.path, now: _time);
      }
    } else {
      final folders = children.where((entry) => entry.isFolder).toList();
      var there = _folder.isEmpty ? null : LocationRules.match(_folder, folders, (entry) => entry.name);
      if (there != null) {
        final owner = list.ownerOfFolder(there.id, _pathIn(there));
        if (owner != null && owner.id != id && !me.replaces.contains(owner.id)) {
          there = null;
          _folder = '';
        }
      }
      await beforeFolder?.call(top, children);
      _check(turn);
      final own =
          there ??
          await api.createFolder(
            _folder.isEmpty ? DeviceList.free(_folderName, _taken(folders.map((entry) => entry.name))) : _folder,
            top,
          );
      _check(turn);
      _folder = own.name;
      base = (entry: own, path: own.name);
      me.take(own.id, _pathIn(own), now: _time);
      loose = loose.where((name) => name != own.name).toList();
    }
    _isSettled = true;
    _change(me);
    _base = base;
    _isMissing = false;
    await save();
    try {
      // writes it
      await meet(top, await api.children(top));
    } on DrimeException {
      // with the next listing
    }
    _check(turn);
    return base;
  }

  /// All folders of this library any device ever backed up to, from the lists in "Camera uploads" and this phone. What
  /// Drime does not know yet is added.
  Future<List<BackupLocation>> places(DrimeEntry? top, List<DrimeEntry> children) async {
    final turn = _turn;
    final file = DrimeKeptFile(api, LocationRules.file, LocationRules.isFile);
    final copies = (await file.read(children)).copies;
    _check(turn);
    var stored = const <BackupLocation>[];
    for (final copy in copies.reversed) {
      stored = LocationRules.union(stored, BackupLocation.list(copy.json['folders']));
    }
    final own = _known;
    final all = LocationRules.union(own, stored);
    _known = all;
    final ids = {for (final place in stored) place.id};
    if (top != null && !own.every((place) => ids.contains(place.id))) {
      try {
        await file.write(
          {
            'version': 1,
            'folders': [for (final place in all) place.toJson()],
          },
          top,
          copies,
        );
      } on DrimeException {
        // the next listing tries again
      }
    }
    await save();
    return all.where((place) => place.workspace == library).toList();
  }
}
