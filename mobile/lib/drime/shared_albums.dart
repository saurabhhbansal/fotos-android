import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_sharing.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/drime/shared_notes.dart';
import 'package:immich_mobile/drime/synced_album.dart';

/// Somebody a shared album is shared with. `canEdit` null: Drime did not say
typedef SharedPerson = ({int? id, String email, String? name, bool? canEdit});

class SharedAlbum {
  final int folder;
  final String hash;
  final bool isMine;

  /// The copy of an iCloud Shared Album that the iPhone app keeps in Drime. Here it is only shown.
  final bool isSynced;
  String name;

  /// null: Drime did not say; it decides when adding is tried
  bool? canAdd;
  ({int? id, String email, String? name})? owner;
  List<SharedPerson> people;

  /// Drime has said who has access: no [people] means nobody then
  bool arePeopleKnown;
  List<SharedPhoto> photos;

  /// The album of the library it was made from, and the files of that album that are in it
  String? source;
  Set<int> copied;
  DrimeLink? link;

  // Only on this phone
  bool isPinned;

  /// null: not chosen, from the oldest to the newest
  String? order;

  /// Whether the people in it may add photos, as last set for all of them: the first choice for the next invitation
  bool? guestsAdd;
  DateTime changed;

  SharedAlbum({
    required this.folder,
    required this.hash,
    required this.isMine,
    required this.name,
    required this.changed,
    this.isSynced = false,
    this.canAdd,
    this.owner,
    this.people = const [],
    this.arePeopleKnown = false,
    this.photos = const [],
    this.source,
    Set<int>? copied,
    this.link,
    this.isPinned = false,
    this.order,
    this.guestsAdd,
  }) : copied = copied ?? {};

  bool get letsAdd => people.isEmpty ? guestsAdd ?? false : people.any((person) => person.canEdit ?? false);

  DrimeEntry get entry => DrimeEntry(id: folder, name: name, type: 'folder', hash: hash);

  /// The same with only these photos
  SharedAlbum showing(List<SharedPhoto> photos) => SharedAlbum(
    folder: folder,
    hash: hash,
    isMine: isMine,
    name: name,
    changed: changed,
    canAdd: canAdd,
    owner: owner,
    people: people,
    arePeopleKnown: arePeopleKnown,
    photos: photos,
    source: source,
    copied: copied,
    link: link,
    isPinned: isPinned,
    order: order,
    guestsAdd: guestsAdd,
    isSynced: isSynced,
  );

  Map<String, Object?> toJson() => {
    'folder': folder,
    'hash': hash,
    'mine': isMine,
    'synced': isSynced,
    'name': name,
    'canAdd': canAdd,
    'owner': owner == null ? null : {'id': owner!.id, 'email': owner!.email, 'name': owner!.name},
    'people': [
      for (final person in people)
        {'id': person.id, 'email': person.email, 'name': person.name, 'canEdit': person.canEdit},
    ],
    'peopleKnown': arePeopleKnown,
    'photos': [for (final photo in photos) photo.toJson()],
    'source': source,
    'copied': copied.toList(),
    'link': link?.toJson(),
    'pinned': isPinned,
    'chosenOrder': order,
    'guestsAdd': guestsAdd,
    'changed': changed.millisecondsSinceEpoch,
  };

  factory SharedAlbum.fromJson(Map<String, dynamic> json) => SharedAlbum(
    folder: json['folder'] as int,
    hash: json['hash'] as String,
    isMine: json['mine'] == true,
    isSynced: json['synced'] == true,
    name: json['name'] as String,
    canAdd: json['canAdd'] as bool?,
    owner: switch (json['owner']) {
      final Map owner => (id: owner['id'] as int?, email: owner['email'] as String, name: owner['name'] as String?),
      _ => null,
    },
    people: [
      for (final person in (json['people'] as List).cast<Map>())
        (
          id: person['id'] as int?,
          email: person['email'] as String,
          name: person['name'] as String?,
          canEdit: person['canEdit'] as bool?,
        ),
    ],
    arePeopleKnown: json['peopleKnown'] == true,
    photos: [for (final photo in (json['photos'] as List).cast<Map<String, dynamic>>()) SharedPhoto.fromJson(photo)],
    source: json['source'] as String?,
    copied: (json['copied'] as List? ?? const []).cast<int>().toSet(),
    link: DrimeLink.fromJson(json['link']),
    isPinned: json['pinned'] == true,
    // ('order' of earlier versions was newest first without anybody having chosen it)
    order: json['chosenOrder'] as String?,
    guestsAdd: json['guestsAdd'] as bool?,
    changed: DateTime.fromMillisecondsSinceEpoch(json['changed'] as int, isUtc: true),
  );
}

/// A photo of the library to be copied: its file in Drime, or as the editor left it a file on this phone
typedef SharedSource = ({
  DrimeEntry main,
  DrimeEntry? motion,
  File? edited,
  DateTime taken,
  Duration? offset,
  double? ratio,
  Duration? duration,
});

typedef SharedResult = ({int done, int failed, String? reason});

/// Albums shared between people who use this app or the one for the iPhone, on nothing but Drime's own accounts
/// (`SharedAlbums.swift`): a folder "Shared/(name)" in the app's folder of the owner's Drime, shared with Drime's own
/// permissions. What is in it are copies made by Drime. The library itself is never moved or shared, and such a copy is
/// never taken for a backup, because it goes away with the album or when somebody removes it there.
class SharedAlbums {
  static const folderName = 'Shared';
  static const _name = 'Fotos';
  static const _before = 'HomeRoll Drime';
  static const _spare = 'Fotos App';

  /// Copied by Drime in one request
  static const _batch = 20;

  final DrimeApi api;
  final DrimeLibrary library;
  final File _file;
  final DateTime Function() _now;

  /// The folder that holds "Shared" instead of the app's own, for a check
  final DrimeEntry? home;

  /// Something is shown differently now.
  void Function()? changed;

  /// Goes up with each change of what is shown
  int revision = 0;

  /// Whether this is the ID of a shared album in the app
  static bool isId(String id) => id.startsWith('00000000-0000-4000-8005-');

  /// Whom the copies of iCloud Shared Albums belong to in the app
  static const icloudId = '00000000-0000-4000-8006-000000000001';

  /// The checksums of what is in shared albums begin with this in the app: it is no photo of the library.
  static const copyMark = 'drime:';

  List<SharedAlbum> _albums = [];
  int? _account;
  String? _accountName;

  /// Every folder ever seen as a shared album
  Set<int> _folders = {};
  final Map<int, SharedNotes?> _notes = {};
  final Map<int, SyncedAlbum?> _syncedNotes = {};
  final Set<int> _withNotes = {};
  DateTime? _refreshed;
  Future<void>? _running;
  int _generation = 0;

  /// Why the last refresh was incomplete
  String? problem;

  SharedAlbums(this.api, this.library, {required Directory directory, this.home, DateTime Function()? now})
    : _file = File('${directory.path}/shared-albums.json'),
      _hidden = HiddenStore(directory),
      _now = now ?? DateTime.now;

  /// Those that are shown: the person's own, and of others what they let in; without what they hid
  List<SharedAlbum> get albums => _shown ??= [
    for (final album in _albums)
      if (album.isMine || album.isSynced && !_isHidden(album) || _isIn(album)) _without(album),
  ];
  List<SharedAlbum>? _shown;

  bool _isHidden(SharedAlbum album) =>
      _list.isHidden(HiddenKind.album, album.folder) || _list.isHidden(HiddenKind.person, album.owner?.id);
  bool _isIn(SharedAlbum album) => !_isHidden(album) && _list.isLetIn(HiddenKind.album, album.folder);

  SharedAlbum _without(SharedAlbum album) {
    final photos = [
      for (final photo in album.photos)
        if (!_list.isHidden(HiddenKind.photo, photo.entry.id) && !_list.isHidden(HiddenKind.person, photo.writer))
          photo,
    ];
    return photos.length == album.photos.length ? album : album.showing(photos);
  }

  /// Albums of others nobody has answered yet: only their name and who it is are shown.
  List<SharedAlbum> get invitations => [
    for (final album in _albums)
      if (!album.isMine && !album.isSynced && !_isHidden(album) && !_isIn(album)) album,
  ];

  // What somebody hid

  bool hidesComment(int id, int? user) =>
      _list.isHidden(HiddenKind.comment, id) || _list.isHidden(HiddenKind.person, user);

  final HiddenStore _hidden;
  HiddenList get _list => _hidden.list;
  List<HiddenEntry> get hidden => _list.hidden;

  /// Hides or shows several at once, here right away and on the other devices once Drime was told
  Future<void> hide(Iterable<({HiddenKind kind, int id, String? name})> all, {required bool isHidden}) async {
    _me;
    for (final (:kind, :id, :name) in all) {
      _hidden.list = _list.changed(kind, id, isHidden: isHidden, at: _now(), name: name);
    }
    _hidden.isUnsent = true;
    await _hidden.save();
    _showAnew();
    // (what does not work now is tried again with the next look into the albums)
    unawaited(_syncHidden());
  }

  /// Somebody was hidden, blocked or let in, and Drime does not know yet.
  bool get hasUnsent => _hidden.isUnsent;

  Future<void> shareHidden() => _syncHidden();

  void _showAnew() {
    _byId = null;
    _shown = null;
    changed?.call();
  }

  /// Nothing goes on after this
  Future<void> close() async {
    _generation++;
    await _syncing?.timeout(const Duration(seconds: 2), onTimeout: () {});
    await _hidden.save();
  }

  final Map<int, HiddenList> _readHidden = {};
  Future<void>? _syncing;

  /// Reads what the other devices know, and sends what is new here.
  Future<void> _syncHidden() => _syncing ??= _syncHiddenNow().whenComplete(() => _syncing = null);

  Future<void> _syncHiddenNow() async {
    final generation = _generation;
    try {
      for (var tries = 0; tries < 3; tries++) {
        final device = library.devices.id;
        final root = await _root(create: _hidden.isUnsent);
        if (root == null || generation != _generation) {
          return;
        }
        final files = [
          for (final file in await api.children(root))
            if (!file.isFolder && HiddenList.isFile(file.name) && file.size <= HiddenList.maxBytes) file,
        ];
        for (final file in files) {
          if (!_readHidden.containsKey(file.id)) {
            final bytes = <int>[];
            await (await api.download(file.hash)).forEach(bytes.addAll);
            if (HiddenList.read(bytes) case final list?) {
              _readHidden[file.id] = list;
            }
          }
        }
        if (generation != _generation) {
          return;
        }
        final all = _list.merged(files.map((file) => _readHidden[file.id]).nonNulls);
        if (!all.isSame(_list)) {
          _hidden.list = all;
          await _hidden.save();
          _showAnew();
        }
        if (!_hidden.isUnsent) {
          return;
        }
        final sent = _list;
        final file = File('${Directory.systemTemp.path}/fotos-${DrimeOAuth.random(9)}.json');
        try {
          await file.writeAsString(jsonEncode(sent.toJson()), flush: true);
          final entry = await _send(file, HiddenList.fileName(device), _now(), root);
          _readHidden[entry.id] = sent;
          if (generation != _generation) {
            // (the next look puts them together)
            return;
          }
          // this device's own earlier ones, of those only what was read
          await api.trash([
            for (final old in files)
              if (old.id != entry.id && HiddenList.isFile(old.name, of: device) && _readHidden.containsKey(old.id))
                old.id,
          ]);
        } finally {
          if (file.existsSync()) {
            await file.delete();
          }
        }
        if (generation != _generation) {
          return;
        }
        if (sent.isSame(_list)) {
          _hidden.isUnsent = false;
          await _hidden.save();
          return;
        }
        // changed meanwhile: once more
      }
    } on DrimeException {
      // with the next look
    } on IOException {
      // as well
    }
  }

  Map<int, SharedPhoto>? _byId;

  Map<int, SharedPhoto> get _photos => _byId ??= {
    for (final album in albums)
      for (final photo in album.photos) photo.entry.id: photo,
  };

  SharedAlbum? album(int folder) => albums.where((album) => album.folder == folder).firstOrNull;

  /// As it is in Drime, whatever is hidden
  SharedAlbum? _find(int folder) => _albums.where((album) => album.folder == folder).firstOrNull;
  SharedAlbum _require(int folder) =>
      _find(folder) ?? (throw const DrimeException(404, 'This shared album is no longer available.'));
  SharedAlbum require(int folder) =>
      album(folder) ?? (throw const DrimeException(404, 'This shared album is no longer available.'));
  SharedAlbum? copyOf(String source) => _albums.where((album) => album.isMine && album.source == source).firstOrNull;

  /// A file of a shared album, the motion of a Live Photo included
  DrimeEntry? entry(int id) =>
      _photos[id]?.entry ?? _photos.values.map((photo) => photo.motion).nonNulls.where((m) => m.id == id).firstOrNull;

  bool holds(DrimeEntry entry) => _folders.contains(entry.parentId);

  /// To be waited for before [holds] is asked about a file found by its content: on a new phone no folder is known yet.
  Future<void> known() async {
    if (_folders.isEmpty && _refreshed == null) {
      await refresh();
    }
  }

  // Kept on this phone, so that the albums show at once

  Future<void> load(DrimeAccount? account) async {
    _account = account?.id;
    _accountName = account?.name;
    try {
      final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      if (json['account'] == account?.id) {
        _albums = [for (final album in json['albums'] as List) SharedAlbum.fromJson(album as Map<String, dynamic>)];
        _folders = (json['folders'] as List).cast<int>().toSet();
      }
    } catch (_) {
      _albums = [];
    }
    if (account != null) {
      await _hidden.begin(account.id, [
        for (final album in _albums)
          if (!album.isMine) (id: album.folder, name: album.name),
      ], _now());
    }
    _byId = null;
    _shown = null;
  }

  Future<void> _saving = Future.value();

  Future<void> _save() {
    final generation = _generation;
    return _saving = _saving.then((_) async {
      if (generation != _generation) {
        return;
      }
      final partial = File('${_file.path}.new');
      await partial.writeAsString(
        jsonEncode({
          'account': _account,
          'albums': [for (final album in _albums) album.toJson()],
          'folders': _folders.toList(),
        }),
        flush: true,
      );
      await partial.rename(_file.path);
    });
  }

  Future<void> _publish() async {
    _byId = null;
    _shown = null;
    await _save();
    revision++;
    changed?.call();
  }

  /// Another account, or none: nothing of the last one, or of the people in its albums, stays.
  Future<void> clear(DrimeAccount? next) async {
    _generation++;
    await _saving.catchError((_) {});
    _account = next?.id;
    _accountName = next?.name;
    _albums = [];
    _folders = {};
    _notes.clear();
    _syncedNotes.clear();
    _withNotes.clear();
    await _hidden.forget();
    _readHidden.clear();
    if (next != null) {
      await _hidden.begin(next.id, const [], _now());
    }
    _byId = null;
    _shown = null;
    _refreshed = null;
    _running = null;
    problem = null;
    if (_file.existsSync()) {
      await _file.delete();
    }
  }

  // Reading

  /// At most every ten minutes, unless it is [force]d.
  Future<void> refresh({bool force = false}) async {
    if (_running case final running?) {
      await running;
      if (!force) {
        return;
      }
      if (_running case final other?) {
        return other;
      }
    }
    final last = _refreshed;
    if (!force && last != null && _now().difference(last) < const Duration(minutes: 10)) {
      return;
    }
    final running = _running = _load();
    await running.whenComplete(() {
      if (identical(_running, running)) {
        _running = null;
      }
    });
  }

  Future<void> _load() async {
    final me = _account;
    final generation = _generation;
    if (me == null) {
      return;
    }
    final folders = _folders.length;
    String? trouble;
    await _syncHidden();
    try {
      final known = {for (final album in _albums) album.folder};
      final home = await _home(create: false);
      final own = home == null ? const <DrimeEntry>[] : await _ownFolders(home);
      final list = <SharedAlbum>[for (final folder in own) await _read(folder, isMine: true)];
      try {
        list.addAll(await _others({for (final folder in own) folder.id}));
      } on DrimeException catch (error) {
        trouble = explain(error);
        list.addAll(_albums.where((album) => !album.isMine && !album.isSynced));
      }
      try {
        list.addAll(home == null ? const [] : await _syncedAlbums(home));
      } on DrimeException catch (error) {
        trouble ??= explain(error);
        list.addAll(_albums.where((album) => album.isSynced));
      }
      if (generation != _generation) {
        return;
      }
      // made or left while this was loading
      final now = {for (final album in _albums) album.folder};
      final read = {for (final album in list) album.folder};
      list
        ..removeWhere((album) => known.contains(album.folder) && !now.contains(album.folder))
        ..addAll(_albums.where((album) => !known.contains(album.folder) && !read.contains(album.folder)));
      final before = jsonEncode(_albums);
      _albums = list;
      _folders.addAll(list.map((album) => album.folder));
      if (jsonEncode(list) != before) {
        await _publish();
      } else if (_folders.length != folders) {
        await _save();
      }
    } on DrimeException catch (error) {
      trouble = explain(error);
    }
    if (generation != _generation) {
      return;
    }
    // only a good answer counts: a failed one is asked for again
    if (trouble == null) {
      _refreshed = _now();
    }
    problem = trouble;
  }

  /// iCloud Shared Albums, as the iPhone app copied them to Drime (`AlbumSync.swift`). What isn't in its notes is no
  /// photo of the album.
  Future<List<SharedAlbum>> _syncedAlbums(DrimeEntry home) async {
    final root = await api.findFolder(SyncedAlbum.folderName, home);
    if (root == null) {
      return const [];
    }
    final albums = <SharedAlbum>[];
    for (final folder in (await api.children(root, type: 'folder')).where((entry) => entry.isFolder)) {
      // never a backup, also when nothing is known about it
      _folders.add(folder.id);
      final files = await api.children(folder);
      final file = files
          .where((file) => SyncedAlbum.isFile(file))
          .fold<DrimeEntry?>(null, (newest, file) => newest == null || newest.id < file.id ? file : newest);
      if (file == null) {
        continue;
      }
      if (!_syncedNotes.containsKey(file.id)) {
        _syncedNotes[file.id] = SyncedAlbum.read(await _content(file, SyncedAlbum.maxBytes));
      }
      final notes = _syncedNotes[file.id];
      final photos = notes?.photos(files) ?? const [];
      if (notes == null || photos.isEmpty) {
        continue;
      }
      final before = _find(folder.id);
      albums.add(
        SharedAlbum(
          folder: folder.id,
          hash: folder.hash,
          isMine: false,
          isSynced: true,
          name: SharedText.title(notes.title, 'Shared Album'),
          canAdd: false,
          owner: (id: null, email: '', name: 'iCloud'),
          arePeopleKnown: true,
          photos: photos,
          isPinned: before?.isPinned ?? false,
          order: before?.order,
          changed: _changed(folder, [for (final photo in photos) photo.entry], before),
        ),
      );
    }
    return albums;
  }

  Future<List<SharedAlbum>> _others(Set<int> own) async {
    final found = await api.foldersSharedWithMe();
    // an answer with own folders in it is not the list that was asked for: none of it counts
    if (found.any((folder) => own.contains(folder.entry.id))) {
      throw const DrimeException(0, 'Drime didn’t return the albums shared with you.');
    }
    final albums = <SharedAlbum>[];
    for (final folder in found.take(100)) {
      if (folder.people?.any((person) => person.isOwner == true && person.id == _account) ?? false) {
        continue;
      }
      _folders.add(folder.entry.id);
      try {
        final album = await _read(folder.entry, isMine: false, known: folder.people)
          ..canAdd = folder.canAdd;
        // any folder can be shared; only those with photos, or made by this app, are albums
        if (album.photos.isNotEmpty || _withNotes.contains(folder.entry.id)) {
          albums.add(album);
        }
      } on DrimeException catch (error) {
        if (error.status != 403 && error.status != 404) {
          rethrow;
        }
      }
    }
    return albums;
  }

  /// The app's own folder at the top of the Drive (`AppFolder.swift`). One somebody made themselves with that name is left
  /// alone. null: there is none, and it is not to be made
  Future<DrimeEntry?> _home({required bool create}) async => home ?? await folderIn(api, create: create);

  /// The one in the workspace of [api]. Everything that belongs to the account is in the personal one, the analysis in
  /// that of the library.
  static Future<DrimeEntry?> folderIn(DrimeApi api, {required bool create}) async {
    if (await api.findFolder(_before, null) case final old?) {
      return old;
    }
    final named = (await api.children(
      null,
      type: 'folder',
      query: _name,
    )).where((entry) => entry.isFolder && (entry.name == _name || entry.name == _spare)).toList();
    if (named.isNotEmpty) {
      final foreign = {for (final folder in await api.foldersSharedWithMe()) folder.entry.id};
      final own = [
        for (final entry in named)
          if (!foreign.contains(entry.id)) (entry: entry, content: await api.children(entry)),
      ];
      bool isOurs(DrimeEntry entry) =>
          const {folderName, SyncedAlbum.folderName, 'AI Assistants', 'AI Assistants (Android)'}.contains(entry.name) ||
          entry.name.startsWith('analysis-v');
      final ours =
          own.where((folder) => folder.content.any(isOurs)).firstOrNull ??
          own.where((folder) => folder.content.isEmpty).firstOrNull;
      if (ours != null) {
        return ours.entry;
      }
    }
    return create ? api.folder(named.any((entry) => entry.name == _name) ? _spare : _name, null) : null;
  }

  /// A folder of the app that is not shared. The one for shared albums is made as well: by it every app knows the folder
  /// they lie in.
  Future<DrimeEntry> appFolder(String name) async {
    await _root(create: true);
    return api.folder(name, await _home(create: true));
  }

  Future<DrimeEntry?> _root({required bool create}) async {
    final home = await _home(create: create);
    if (home == null) {
      return null;
    }
    return create ? api.folder(folderName, home) : api.findFolder(folderName, home);
  }

  Future<List<DrimeEntry>> _ownFolders([DrimeEntry? home]) async {
    final root = home == null ? await _root(create: false) : await api.findFolder(folderName, home);
    if (root == null) {
      return const [];
    }
    final folders = (await api.children(root, type: 'folder')).where((entry) => entry.isFolder).toList();
    _folders.addAll(folders.map((folder) => folder.id));
    return folders;
  }

  Future<SharedAlbum> _read(DrimeEntry folder, {required bool isMine, List<DrimePerson>? known}) async {
    final files = await api.children(folder);
    if (files.any((file) => SharedNotes.isFile(file.name))) {
      _withNotes.add(folder.id);
    }
    final notes = await _readNotes(files);
    final photos = SharedPhoto.build(
      files,
      SharedNotes.merge(notes),
      names: {for (final file in notes) file.writer: file.writerName},
    );
    final before = _find(folder.id);
    List<DrimePerson>? people = known;
    if (people == null) {
      try {
        people = (await api.sharedFolder(folder.id)).people;
      } on DrimeException {
        people = null;
      }
    }
    final owner = people?.where((person) => person.isOwner == true).firstOrNull;
    return SharedAlbum(
      folder: folder.id,
      hash: folder.hash,
      isMine: isMine,
      name: SharedText.title(folder.name, 'Shared Album'),
      canAdd: isMine ? true : before?.canAdd,
      owner: isMine
          ? null
          : owner == null
          ? before?.owner
          : (id: owner.id, email: owner.email, name: _label(owner)),
      people: people == null ? before?.people ?? const [] : _withoutUs(people, before?.people ?? const []),
      arePeopleKnown: people != null || (before?.arePeopleKnown ?? false),
      photos: photos,
      source: before?.source,
      copied: before?.copied,
      link: before?.link,
      isPinned: before?.isPinned ?? false,
      order: before?.order,
      guestsAdd: before?.guestsAdd,
      changed: _changed(folder, files, before),
    );
  }

  /// When something last came into the folder. The app's own notes don't count.
  DateTime _changed(DrimeEntry folder, List<DrimeEntry> files, SharedAlbum? before) {
    DateTime? last;
    for (final file in files) {
      final created = file.createdAt;
      if (created != null && !SharedNotes.isFile(file.name) && (last == null || created.isAfter(last))) {
        last = created;
      }
    }
    return last ?? folder.createdAt ?? before?.changed ?? _now().toUtc();
  }

  static String? _label(DrimePerson person) {
    final name = SharedText.title(person.name ?? person.email, '');
    return name.isEmpty ? null : name;
  }

  /// Everybody but the owner and this account. What Drime leaves out about a permission stays as last set here.
  List<SharedPerson> _withoutUs(List<DrimePerson> people, List<SharedPerson> known) => [
    for (final person in people.where((person) => person.isOwner != true && person.id != _account).take(200))
      if (known
              .where(
                (old) => old.id != null && old.id == person.id || old.email.toLowerCase() == person.email.toLowerCase(),
              )
              .firstOrNull
          case final old)
        (
          id: person.id ?? old?.id,
          email: SharedText.title(person.email, ''),
          name: _label(person),
          canEdit: person.canEdit ?? old?.canEdit,
        ),
  ];

  Future<SharedNotes?> _note(DrimeEntry file) async {
    if (!_notes.containsKey(file.id)) {
      _notes[file.id] = SharedNotes.read(await _content(file, SharedNotes.maxBytes));
    }
    return _notes[file.id];
  }

  /// Not much more than [most] of it
  Future<List<int>> _content(DrimeEntry file, int most) async {
    final bytes = <int>[];
    await for (final part in await api.download(file.hash)) {
      bytes.addAll(part);
      if (bytes.length > most) {
        break;
      }
    }
    return bytes;
  }

  static Iterable<DrimeEntry> _noteFiles(List<DrimeEntry> files) => files.where(
    (file) => !file.isFolder && SharedNotes.isFile(file.name) && file.size > 0 && file.size <= SharedNotes.maxBytes,
  );

  static List<T> _last<T>(List<T> list, int count) => list.length <= count ? list : list.sublist(list.length - count);

  /// The newest of each writer. One that can't be read only costs what it says.
  Future<List<SharedNotes>> _readNotes(List<DrimeEntry> files) async {
    final newest = <String, DrimeEntry>{};
    for (final file in _noteFiles(files)) {
      final writer = SharedNotes.writerOf(file.name);
      if ((newest[writer]?.id ?? 0) < file.id) {
        newest[writer] = file;
      }
    }
    final notes = <SharedNotes>[];
    for (final file in _last(newest.values.toList()..sort((a, b) => a.id - b.id), SharedNotes.maxFiles)) {
      try {
        if (await _note(file) case final note?) {
          notes.add(note);
        }
      } on DrimeException {
        continue;
      } on IOException {
        continue;
      }
    }
    return notes;
  }

  // The albums of this account

  SharedAlbum _own(int folder) {
    final album = _require(folder);
    if (!album.isMine) {
      throw const DrimeException(403, 'Only the owner of this album can do this.');
    }
    return album;
  }

  int get _me => _account ?? (throw const DrimeException.notConnected());

  /// [isPlain]: for a link. Its visitors see every file, so the app's notes stay out.
  Future<SharedAlbum> create(String rawName, {bool isPlain = false}) async {
    final me = _me;
    final root = (await _root(create: true))!;
    final taken = {for (final folder in await api.children(root, type: 'folder')) folder.name.toLowerCase()};
    final base = SharedText.folderName(rawName, 'Shared Album');
    var name = base;
    for (var number = 2; taken.contains(name.toLowerCase()); number++) {
      name = '$base $number';
    }
    final folder = await api.folder(name, root);
    if (!folder.isFolder || folder.hash.isEmpty) {
      throw const DrimeException.unexpected();
    }
    _folders.add(folder.id);
    final album = SharedAlbum(
      folder: folder.id,
      hash: folder.hash,
      isMine: true,
      name: name,
      canAdd: true,
      arePeopleKnown: true,
      changed: _now().toUtc(),
    );
    _albums = [..._albums, album];
    if (!isPlain) {
      // marks the folder as an album of this app for those it is shared with, even while it is empty
      try {
        await _write(SharedNotes(writer: me, writerName: _myName), album.entry, me, const []);
      } on DrimeException {
        // only a mark
      }
    }
    await _publish();
    return album;
  }

  /// The shared album with the copies of an album of the library, made once
  Future<SharedAlbum> folderFor(String source, String name, {required bool isPlain}) async {
    final there = {for (final folder in await _ownFolders()) folder.id};
    if (copyOf(source) case final known? when there.contains(known.folder)) {
      return known;
    }
    final album = await create(name, isPlain: isPlain)
      ..source = source;
    await _save();
    return album;
  }

  String? get _myName => switch (SharedText.title(_accountName ?? '', '')) {
    '' => null,
    final name => name,
  };

  /// Asks Drime, which may have been told something else in the meantime.
  Future<DrimeLink?> readLink(int folder) async {
    final album = _own(folder);
    final before = album.link;
    var link = await api.link(folder);
    if (link != null && link.isLocked == null && link.hash == before?.hash) {
      link = DrimeLink(hash: link.hash, download: link.download, expires: link.expires, isLocked: before?.isLocked);
    }
    _require(folder).link = link;
    await _save();
    return link;
  }

  Future<DrimeLink> setLink(int folder, {String? password, DateTime? expires, required bool download}) async {
    _own(folder);
    final exists = await api.link(folder) != null;
    final link = await api.setLink(folder, exists: exists, password: password, expires: expires, download: download);
    _require(folder).link = link;
    await _save();
    return link;
  }

  Future<void> removeLink(int folder) async {
    _own(folder);
    await api.removeLink(folder);
    _find(folder)?.link = null;
    await _save();
  }

  Future<void> rename(int folder, String rawName) async {
    final album = _own(folder);
    final name = SharedText.folderName(rawName, album.name);
    if (name != album.name) {
      await api.rename(folder, name);
      _require(folder).name = name;
      await _publish();
    }
  }

  /// Order and pin are only for this phone.
  Future<void> arrange(int folder, {bool? isPinned, String? order}) async {
    final album = _require(folder);
    album
      ..isPinned = isPinned ?? album.isPinned
      ..order = order ?? album.order;
    await _publish();
  }

  // People

  Future<void> _setPeople(int folder, List<DrimePerson> people, {SharedPerson? Function(SharedPerson person)? fix}) {
    final album = _require(folder);
    album
      ..people = [for (final person in _withoutUs(people, album.people)) fix?.call(person) ?? person]
      ..arePeopleKnown = true;
    return _publish();
  }

  static SharedPerson _may(SharedPerson person, bool canEdit) =>
      (id: person.id, email: person.email, name: person.name, canEdit: canEdit);

  /// Only after the person confirmed the address and what the other may do. false: Drime took the invitation, but does
  /// not list the person (yet)
  Future<bool> invite(int folder, String rawEmail, {required bool canEdit}) async {
    _own(folder);
    final email = SharedText.email(rawEmail) ?? (throw const DrimeException(400, 'Enter one complete e-mail address.'));
    final people = await api.share(folder, email, canEdit: canEdit);
    bool isIt(String other) => other.toLowerCase() == email.toLowerCase();
    await _setPeople(folder, people, fix: (person) => isIt(person.email) ? _may(person, canEdit) : null);
    return people.any((person) => isIt(person.email));
  }

  Future<void> setPermission(int folder, int user, {required bool canEdit}) async {
    _own(folder);
    final people = await api.changePermission(folder, user, canEdit: canEdit);
    await _setPeople(folder, people, fix: (person) => person.id == user ? _may(person, canEdit) : null);
  }

  /// The same for everybody in the album. It is also the first choice for the next invitation.
  Future<void> setGuestsAdd(int folder, {required bool canEdit}) async {
    final others = [
      for (final person in _own(folder).people)
        if (person.canEdit != canEdit) person,
    ];
    for (final person in others) {
      if (person.id case final id?) {
        await setPermission(folder, id, canEdit: canEdit);
      }
    }
    if (others.any((person) => person.id == null)) {
      throw const DrimeException(
        409,
        'Drime didn’t say who this person is, so access can’t be changed here. Change it on drime.cloud.',
      );
    }
    _require(folder).guestsAdd = canEdit;
    await _save();
  }

  Future<void> removePerson(int folder, int user) async {
    _own(folder);
    final people = await api.unshare(folder, user);
    await _setPeople(folder, people);
    if (people.any((person) => person.id == user)) {
      throw const DrimeException(0, 'This person still has access. Please try again.');
    }
  }

  /// Takes everybody's access away; the album stays.
  Future<void> stopSharing(int folder) async {
    if (!_own(folder).arePeopleKnown) {
      throw const DrimeException(
        409,
        'Drime didn’t say who has access, so sharing can’t be stopped here. Stop it on drime.cloud, or delete the album.',
      );
    }
    for (var steps = 0; _own(folder).people.isNotEmpty && steps < 300; steps++) {
      final id =
          _own(folder).people.first.id ??
          (throw const DrimeException(
            409,
            'Drime didn’t say who this person is, so access can’t be changed here. Change it on drime.cloud.',
          ));
      await removePerson(folder, id);
    }
  }

  /// The folder with the copies goes to Drime's trash. The library is not touched.
  Future<void> delete(int folder) async {
    final album = _own(folder);
    if ((await _ownFolders()).every((entry) => entry.id != folder)) {
      throw const DrimeException(404, 'This shared album is no longer available.');
    }
    if ((await api.children(album.entry)).any((entry) => library.entry(entry.id) != null)) {
      throw const DrimeException(
        409,
        'Your backup relies on a file in this album, so the album was not deleted. You can stop sharing it.',
      );
    }
    // in the trash nobody else reaches it; the access goes first where Drime said who has it
    if (album.arePeopleKnown) {
      try {
        await stopSharing(folder);
      } on DrimeException {
        // the trash ends it
      }
    }
    // also one made on the web, on another device or before a reinstall, which this phone does not know of: it would open
    // the folder again if that is ever restored
    try {
      await api.removeLink(folder);
    } on DrimeException {
      // there is none, or as above
    }
    await api.trash([folder]);
    _albums = _albums.where((album) => album.folder != folder).toList();
    await _publish();
  }

  /// Gives up access to somebody else's album.
  Future<void> leave(int folder) async {
    if (_require(folder) case final album when album.isMine || album.isSynced) {
      throw DrimeException(
        409,
        album.isMine
            ? 'This is your own album.'
            : 'This album comes from iCloud. It can only be changed on your iPhone.',
      );
    }
    await api.leaveShare(folder);
    _albums = _albums.where((album) => album.folder != folder).toList();
    await _publish();
  }

  // Photos

  static bool _stops(DrimeException error) => const {0, 401, 429, 499, 504, 507}.contains(error.status);
  static bool _isRefused(DrimeException error) => const {403, 404, 409, 422}.contains(error.status);
  static const _elsewhere = DrimeException(409, 'Drime didn’t copy this item into the shared album.');

  static String explain(DrimeException error) => switch (error.status) {
    403 => 'Drime didn’t allow this.',
    404 => 'Drime can’t find this album, or it is no longer shared with you.',
    _ => error.message,
  };

  /// Adds photos of the library as copies made by Drime. [isPlain]: only the pictures and videos, for the visitors of a
  /// link. `progress`: how many are done. It and `check`, which is asked before each single photo, may throw to stop.
  Future<SharedResult> add(
    int folder,
    List<SharedSource> sources, {
    bool isPlain = false,
    void Function(int done)? progress,
    void Function()? check,
  }) => _inTurn(folder, () => _add(folder, sources, isPlain: isPlain, progress: progress, check: check));

  final Map<int, Future<void>> _turns = {};

  /// Changes to the photos of one album, one after the other: each writes this account's notes anew from the last ones,
  /// and two at once would lose what the other wrote.
  Future<T> _inTurn<T>(int folder, Future<T> Function() work) async {
    final before = _turns[folder];
    final turn = Completer<void>();
    final mine = _turns[folder] = turn.future;
    try {
      await before;
      return await work();
    } finally {
      turn.complete();
      if (identical(_turns[folder], mine)) {
        unawaited(_turns.remove(folder));
      }
    }
  }

  Future<SharedResult> _add(
    int folder,
    List<SharedSource> sources, {
    required bool isPlain,
    void Function(int done)? progress,
    void Function()? check,
  }) async {
    final me = _me;
    final album = _require(folder);
    if (!album.isMine && album.canAdd == false) {
      throw const DrimeException(403, 'You may only look at this album.');
    }
    final before = await api.children(album.entry);
    final own = isPlain ? null : await _ownNotes(before, me);
    final names = AlbumNames(before);
    final notes = <SharedNote>[];
    final done = <int>{};
    var count = 0;
    String? reason;
    for (var at = 0; at < sources.length; at += _batch) {
      final part = sources.skip(at).take(_batch).toList();
      try {
        progress?.call(at);
        final placed = await _placeAll(
          part,
          album,
          names,
          isPlain: isPlain,
          notes: notes,
          done: done,
          progress: progress == null ? null : (placed) => progress(at + placed),
          check: check,
        );
        count = placed.count + count;
        if (placed.error case final error?) {
          reason = explain(error);
          if (_stops(error)) {
            break;
          }
        }
      } on DrimeException catch (error) {
        reason = explain(error);
        if (_stops(error)) {
          break;
        }
      } finally {
        if (album.source != null && done.isNotEmpty) {
          _require(folder).copied.addAll(done);
          await _save();
        }
      }
    }
    if (count > 0) {
      if (own != null && notes.isNotEmpty) {
        try {
          final present = {for (final file in before) file.id};
          await _write(own.notes.updated(notes, present), album.entry, me, own.files);
        } on DrimeException {
          // without the capture times the photos are still in the album
        }
      }
      await _reload(folder);
    }
    return (done: count, failed: sources.length - count, reason: reason);
  }

  /// Several with as few requests as possible; one by one where Drime does not take them together.
  Future<({int count, DrimeException? error})> _placeAll(
    List<SharedSource> sources,
    SharedAlbum album,
    AlbumNames names, {
    required bool isPlain,
    required List<SharedNote> notes,
    required Set<int> done,
    void Function(int placed)? progress,
    void Function()? check,
  }) async {
    var count = 0;
    var rest = sources;
    final claimed = <String>{};
    final together = [
      for (final source in sources)
        if (source.edited == null)
          if ([
            source.main.name,
            if (!isPlain) ?source.motion?.name,
          ].every((name) => names.isFree(name) && claimed.add(AlbumNames.key(name))))
            source,
    ];
    // (Drime copies a file only once per request, and then the number of copies would look wrong)
    if (album.isMine &&
        together.length > 1 &&
        {for (final source in together) source.main.id}.length == together.length) {
      try {
        final copies = await _copies([for (final source in together) source.main], album, names);
        final motions = isPlain
            ? const <DrimeEntry>[]
            : {
                for (final motion in together.map((source) => source.motion).nonNulls) motion.id: motion,
              }.values.toList();
        var moving = const <int, int>{};
        if (motions.isNotEmpty) {
          try {
            moving = await _copies(motions, album, names);
          } on DrimeException {
            moving = const {};
          }
        }
        for (final source in together) {
          done.add(source.main.id);
          if (copies[source.main.id] case final copy?) {
            notes.add(_noteOf(source, copy, moving[source.motion?.id]));
          }
        }
        count = together.length;
        rest = sources.where((source) => !together.contains(source)).toList();
      } on DrimeException catch (error) {
        if (!_isRefused(error)) {
          rethrow;
        }
        // nothing was copied
      }
    }
    DrimeException? problem;
    for (final source in rest) {
      try {
        progress?.call(count);
        check?.call();
        notes.add(await _place(source, album, names, isPlain: isPlain));
        done.add(source.main.id);
        count++;
      } on DrimeException catch (error) {
        problem = error;
        if (_stops(error)) {
          break;
        }
      }
    }
    return (count: count, error: problem);
  }

  SharedNote _noteOf(SharedSource source, int copy, int? motion) => (
    entry: copy,
    added: sharedSeconds(_now()),
    taken: sharedSeconds(source.taken),
    offset: source.offset?.inSeconds,
    ratio: source.ratio,
    durationMs: source.duration?.inMilliseconds,
    live: motion,
    writer: _account,
  );

  /// Copies several files at once: original → copy, as far as that is certain. Drime answers in the order it was asked. A
  /// size that does not fit shows that it did not; then the copies are there without a note.
  Future<Map<int, int>> _copies(List<DrimeEntry> originals, SharedAlbum album, AlbumNames names) async {
    final ids = [for (final original in originals) original.id];
    final made = <DrimeEntry>[
      for (final copy in await api.duplicate(ids, album.folder))
        copy.parentId == null ? await api.entry(copy.id) : copy,
    ];
    final checked = SharedSafety.check(ids.toSet(), made, album.folder);
    if (!checked.isRight) {
      // a copy that landed somewhere else, maybe next to the original, goes away again
      await api.trash(checked.stray.where((id) => library.entry(id) == null));
      throw _elsewhere;
    }
    final fits =
        ids.length == 1 ||
        [
          for (final (index, original) in originals.indexed)
            original.size == 0 || made[index].size == 0 || original.size == made[index].size,
        ].every((fits) => fits);
    for (final (index, copy) in made.indexed) {
      final original = fits ? originals[index] : copy;
      final known = copy.copyWith({'file_hash': copy.fileHash ?? original.fileHash});
      names.add(known);
      if (AlbumNames.key(copy.name) != AlbumNames.key(original.name)) {
        // called otherwise by Drime, as the next copy of this name would be
        names.add(known.copyWith({'name': original.name}));
      }
    }
    return fits ? {for (final (index, id) in ids.indexed) id: made[index].id} : const {};
  }

  Future<SharedNote> _place(SharedSource source, SharedAlbum album, AlbumNames names, {required bool isPlain}) async {
    final main = source.main;
    if (source.edited case final edited?) {
      final dot = main.name.lastIndexOf('.');
      final name = '${dot <= 0 ? main.name : main.name.substring(0, dot)}.jpg';
      return _noteOf(source, (await _sendBeside(edited, name, source.taken, album.entry, names)).id, null);
    }
    final copy = await _copyOrSend(main, source.taken, album, names);
    int? motion;
    if (source.motion != null && !isPlain) {
      try {
        motion = await _copyOrSend(source.motion!, source.taken, album, names);
      } on DrimeException {
        motion = null;
      }
    }
    return _noteOf(source, copy, motion);
  }

  /// One file of the library into the album, where it takes the place of no other. Returns the file there.
  Future<int> _copyOrSend(DrimeEntry original, DateTime taken, SharedAlbum album, AlbumNames names) async {
    if (names.same(original.name, original.fileHash) case final there?) {
      return there.id;
    }
    if (names.isFree(original.name) || album.isMine && await _makeWay(original.name, names)) {
      try {
        return (await _copies([original], album, names)).values.firstOrNull ?? (throw _elsewhere);
      } on DrimeException catch (error) {
        if (album.isMine || !_isRefused(error)) {
          rethrow;
        }
      }
    }
    // Drime may not copy across accounts, and nobody can say how it would call a copy whose name is taken: the file
    // itself is sent
    final file = File('${Directory.systemTemp.path}/fotos-shared-${DrimeOAuth.random(9)}');
    try {
      await (await api.download(original.hash)).pipe(file.openWrite());
      if (await file.length() != original.size) {
        throw const DrimeException(0, 'The connection to Drime was lost.');
      }
      return (await _sendBeside(file, original.name, taken, album.entry, names)).id;
    } finally {
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }

  /// Gives the files in an own album that stand in the way of a copy names of their own, so that a large file need not be
  /// loaded and sent. false: Drime refused it.
  Future<bool> _makeWay(String name, AlbumNames names) async {
    for (final holder in names.holders(name)) {
      final wanted = AlbumNames.unique(holder.name, holder.fileHash ?? '${holder.id}');
      final free = names.isFree(wanted) ? wanted : AlbumNames.unique(holder.name, '${holder.id}');
      try {
        await api.rename(holder.id, free);
      } on DrimeException catch (error) {
        if (_isRefused(error)) {
          return false;
        }
        rethrow;
      }
      names.renamed(holder, free);
    }
    return names.isFree(name);
  }

  /// Sends a file under a name only its content has: several people can add photos at the same time, so looking for a free
  /// one would not do. One that is there already is not sent again.
  Future<DrimeEntry> _sendBeside(
    File file,
    String name,
    DateTime modified,
    DrimeEntry folder, [
    AlbumNames? names,
  ]) async {
    final hash = await _hashOf(file);
    if (names?.same(name, hash) case final there?) {
      return there;
    }
    final sent = await _send(file, AlbumNames.unique(name, hash), modified, folder, hash: hash);
    names?.add(sent);
    return sent;
  }

  static Future<String> _hashOf(File file) async => (await sha256.bind(file.openRead()).first).toString();

  /// Takes the place of a file with this [name] in the folder.
  Future<DrimeEntry> _send(File file, String name, DateTime modified, DrimeEntry folder, {String? hash}) async =>
      api.upload((
        file: file,
        name: name,
        size: await file.length(),
        mime: name.endsWith('.json') ? 'application/json' : DrimeMedia.mime(name),
        parentId: folder.id,
        sha256: hash ?? await _hashOf(file),
        lastModified: modified,
      ));

  /// What may be taken out: everything in an own album, in others what this account added
  bool mayRemove(SharedAlbum album, int id) => album.photos.any(
    (photo) => photo.entry.id == id && (album.isMine || photo.writer != null && photo.writer == _account),
  );

  /// Copies in the album go to Drime's trash, never a file of the library, never one outside the folder.
  Future<Set<int>> remove(int folder, Iterable<int> ids) => _inTurn(folder, () => _remove(folder, ids));

  Future<Set<int>> _remove(int folder, Iterable<int> ids) async {
    final me = _me;
    final album = _require(folder);
    if (album.isSynced) {
      return const {};
    }
    final chosen = ids.where((id) => mayRemove(album, id)).toSet();
    final wanted = {
      for (final photo in album.photos)
        if (chosen.contains(photo.entry.id)) ...[photo.entry.id, ?photo.motion?.id],
    };
    final now = await api.children(album.entry);
    final present = {for (final file in now) file.id};
    final gone = SharedSafety.removable(wanted, present, (id) => library.entry(id) != null);
    await api.trash(gone);
    try {
      final own = await _ownNotes(now, me);
      if (own.files.isNotEmpty) {
        await _write(own.notes.updated(const [], present.difference(gone.toSet())), album.entry, me, own.files);
      }
    } on DrimeException {
      // notes about files that are gone are ignored
    }
    await _reload(folder);
    return chosen.where((id) => gone.contains(id) || !present.contains(id)).toSet();
  }

  // Notes

  /// This account's notes in the folder, all versions as one: two phones may have written at once.
  Future<({SharedNotes notes, List<int> files})> _ownNotes(List<DrimeEntry> files, int me) async {
    final own = _noteFiles(files).where((file) => SharedNotes.writerOf(file.name) == '$me').toList()
      ..sort((a, b) => a.id - b.id);
    final read = [for (final file in _last(own, SharedNotes.maxFiles)) ?await _note(file)];
    if (read.any((notes) => notes.fileVersion > SharedNotes.version)) {
      throw const DrimeException(
        409,
        'This album was changed by a newer version of the app. Update the app to add photos.',
      );
    }
    final items = SharedNotes.merge(read).values.toList()..sort((a, b) => a.entry - b.entry);
    return (
      notes: SharedNotes(writer: me, writerName: _myName, items: items),
      files: [for (final file in own) file.id],
    );
  }

  /// Sends the new notes; then those they replace go to the trash, exactly the ones that were read. Each version has a name
  /// of its own, so that none takes the place of what another phone of this account wrote meanwhile.
  Future<void> _write(SharedNotes notes, DrimeEntry folder, int me, List<int> replaced) async {
    final file = File('${Directory.systemTemp.path}/fotos-${DrimeOAuth.random(9)}.json');
    try {
      await file.writeAsString(jsonEncode(notes.toJson()), flush: true);
      final entry = await _sendBeside(file, SharedNotes.fileName(me), _now(), folder);
      _notes[entry.id] = notes;
      _withNotes.add(folder.id);
      await api.trash(replaced.where((id) => id != entry.id));
    } finally {
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }

  Future<void> _reload(int folder) async {
    final album = _find(folder);
    if (album == null) {
      return;
    }
    try {
      final fresh = await _read(album.entry, isMine: album.isMine);
      _albums = [for (final other in _albums) other.folder == folder ? fresh : other];
    } on DrimeException {
      _refreshed = null;
    }
    await _publish();
  }
}
