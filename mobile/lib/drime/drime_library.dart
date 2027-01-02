import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:collection/collection.dart' show MapEquality;
import 'package:crypto/crypto.dart';
import 'package:immich_mobile/domain/utils/raw_files.dart';
import 'package:immich_mobile/drime/catalog_rules.dart';
import 'package:immich_mobile/drime/device_list.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_devices.dart';
import 'package:immich_mobile/drime/drime_records.dart';
import 'package:immich_mobile/drime/drime_trash.dart';
import 'package:immich_mobile/drime/shared_library.dart';
import 'package:immich_mobile/drime/stored_sum.dart';
import 'package:logging/logging.dart';

/// Which kind of file a name stands for, and its type for Drime
abstract final class DrimeMedia {
  static const _videos = {
    'mov': 'video/quicktime',
    'mp4': 'video/mp4',
    'm4v': 'video/x-m4v',
    '3gp': 'video/3gpp',
    'avi': 'video/x-msvideo',
    'mkv': 'video/x-matroska',
    'webm': 'video/webm',
    '3g2': 'video/3gpp2',
    'mts': 'video/mp2t',
    'm2ts': 'video/mp2t',
    'mpg': 'video/mpeg',
    'mpeg': 'video/mpeg',
    'wmv': 'video/x-ms-wmv',
  };
  static const _images = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'heic': 'image/heic',
    'heif': 'image/heif',
    'avif': 'image/avif',
    'bmp': 'image/bmp',
    'tif': 'image/tiff',
    'tiff': 'image/tiff',
    'jxl': 'image/jxl',
    ...rawTypes,
  };

  static String mime(String name) {
    final extension = DrimeApi.extension(name);
    return _images[extension] ?? _videos[extension] ?? 'application/octet-stream';
  }

  static bool isVideo(DrimeEntry entry) =>
      entry.type == 'video' ||
      (entry.mime?.startsWith('video/') ?? false) ||
      _videos.containsKey(DrimeApi.extension(entry.name));

  /// (also by the ending: Drime holds files that were sent without their type)
  static bool isMedia(DrimeEntry entry) =>
      mime(entry.name) != 'application/octet-stream' ||
      entry.type == 'image' ||
      entry.type == 'video' ||
      (entry.mime?.startsWith('image/') ?? false) ||
      (entry.mime?.startsWith('video/') ?? false);
}

class DrimeItem {
  final DrimeEntry entry;

  /// Path below "Camera uploads"; null for a file elsewhere in the Drive that is known to hold a photo of this phone
  final String? folder;
  final bool isVideo;

  /// The motion of a Live Photo is part of its picture
  final bool isMotion;
  final int? motionId;

  final bool isHidden;
  final bool isTrashed;

  /// Base64 of the SHA-256, the form in which the app compares it with the files on this phone. Unique in the library.
  final String checksum;

  /// Other files with the same content, and other forms of a photo of this phone. The library shows them as this one.
  final List<DrimeItem> copies;

  /// The photo that stands for this file
  final int? copyOf;

  const DrimeItem({
    required this.entry,
    required this.folder,
    required this.isVideo,
    required this.isMotion,
    required this.motionId,
    required this.isHidden,
    required this.isTrashed,
    required this.checksum,
    this.copies = const [],
    this.copyOf,
  });

  DrimeItem _with({required bool isHidden, List<DrimeItem> copies = const [], int? copyOf}) => DrimeItem(
    entry: entry,
    folder: folder,
    isVideo: isVideo,
    isMotion: isMotion,
    motionId: motionId,
    isHidden: isHidden,
    isTrashed: isTrashed,
    checksum: checksum,
    copies: copies,
    copyOf: copyOf,
  );

  /// The folders this photo lies in
  Iterable<String> get folders => [?folder, for (final copy in copies) ?copy.folder];

  DateTime get taken =>
      entry.capturedAt ?? entry.lastModified ?? entry.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  /// [files] and [trash]: what is in the library and what of it is in Drime's trash, each with its folder. Files that are
  /// shown as another one have [copyOf].
  static List<DrimeItem> build(
    Iterable<(DrimeEntry, String?)> files,
    Iterable<(DrimeEntry, String?)> trash,
    DrimeHidden hidden,
  ) {
    final all = [
      for (final (entry, folder) in files) (entry, folder, false),
      for (final (entry, folder) in trash) (entry, folder, true),
    ]..sort((a, b) => a.$1.id.compareTo(b.$1.id));
    String key((DrimeEntry, String?, bool) file) {
      final (entry, _, trashed) = file;
      final dot = entry.name.lastIndexOf('.');
      return '$trashed|${entry.parentId}|${(dot <= 0 ? entry.name : entry.name.substring(0, dot)).toLowerCase()}';
    }

    final hiddenKeys = {
      for (final file in all)
        if (hidden.hides(file.$1)) key(file),
    };
    CatalogFile catalog((DrimeEntry, String?, bool) file) {
      final entry = file.$1;
      return (
        id: entry.id,
        folder: entry.parentId,
        name: entry.name,
        size: entry.size,
        date: entry.capturedAt ?? entry.lastModified,
        isDated: entry.capturedAt != null,
      );
    }

    final motionOf = <int, int>{};
    final used = <int>{};
    for (final isTrashed in const [false, true]) {
      final some = all.where((file) => file.$3 == isTrashed).toList();
      final pairs = CatalogRules.pairMotions(
        some.where((file) => DrimeMedia.isVideo(file.$1)).map(catalog),
        some.where((file) => !DrimeMedia.isVideo(file.$1)).map(catalog),
      );
      motionOf.addAll(pairs.motionOf);
      used.addAll(pairs.pictureOf.keys);
    }

    final checksums = <String>{};
    return _withSmallCopies(
      _asOne([
        for (final file in all)
          if (file.$1 case final entry)
            DrimeItem(
              entry: entry,
              folder: file.$2,
              isVideo: DrimeMedia.isVideo(entry),
              isMotion: used.contains(entry.id),
              motionId: motionOf[entry.id],
              isHidden: hidden.hides(entry) || DrimeMedia.isVideo(entry) && hiddenKeys.contains(key(file)),
              isTrashed: file.$3,
              // a file in the trash is no backup: the same photo on this phone is shown, and backed up again
              checksum: file.$3 ? _own(entry) : _checksum(entry, checksums),
            ),
      ]),
    );
  }

  /// A small copy in Drime ("… (Drime preview)", put there by another app) is part of its original, as in the iPhone app:
  /// same name, taken at the same moment. Without that original it is a photo of its own.
  static List<DrimeItem> _withSmallCopies(List<DrimeItem> files) {
    String? originalOf(DrimeItem file) => CatalogRules.copiedName(file.entry.name);
    bool isPicture(DrimeItem file) => !file.isVideo && !file.isMotion && file.copyOf == null;
    final small = [
      for (final file in files)
        if (isPicture(file) && originalOf(file) != null) file,
    ];
    if (small.isEmpty) {
      return files;
    }
    final originals = <(String, bool), List<DrimeItem>>{};
    for (final file in files) {
      if (isPicture(file) && originalOf(file) == null) {
        (originals[(CatalogRules.stem(file.entry.name), file.isTrashed)] ??= []).add(file);
      }
    }
    final found = <int, List<DrimeItem>>{};
    for (final file in small) {
      // (".x": a dot in the name is not an ending)
      final key = (CatalogRules.stem('${originalOf(file)}.x'), file.isTrashed);
      final original = originals[key]?.where((other) => CatalogRules.sameMoment(other.taken, file.taken)).firstOrNull;
      if (original != null) {
        (found[original.entry.id] ??= []).add(file);
      }
    }
    return _join(files, found);
  }

  /// [others] of a photo (by its number) are shown as that photo from now on. When one of them is hidden, it is hidden.
  static List<DrimeItem> _join(List<DrimeItem> files, Map<int, List<DrimeItem>> others) {
    if (others.isEmpty) {
      return files;
    }
    final byId = {for (final file in files) file.entry.id: file};
    for (final MapEntry(key: id, value: added) in others.entries) {
      final photo = byId[id]!;
      final all = [
        ...photo.copies,
        for (final other in added) ...[other, ...other.copies],
      ];
      final isHidden = photo.isHidden || all.any((file) => file.isHidden);
      final copies = [for (final file in all) file._with(isHidden: isHidden, copyOf: id)];
      byId[id] = photo._with(isHidden: isHidden, copies: copies);
      for (final copy in copies) {
        byId[copy.entry.id] = copy;
      }
    }
    return byId.values.toList();
  }

  /// Files with the same content are one photo, a Live Photo only with the same motion. The one with the lowest number
  /// stands for them, so that it is the same one every time. When one of them is hidden, the photo is hidden.
  static List<DrimeItem> _asOne(List<DrimeItem> files) {
    final byId = {for (final file in files) file.entry.id: file};
    final groups = <String, List<DrimeItem>>{};
    for (final file in files) {
      final motion = byId[file.motionId]?.entry;
      if (!file.isMotion && (file.entry.fileHash?.length ?? 0) == 64 && (motion == null || motion.fileHash != null)) {
        (groups['${file.isTrashed}|${file.entry.fileHash}|${motion?.fileHash}'] ??= []).add(file);
      }
    }
    for (final group in groups.values.where((group) => group.length > 1)) {
      final isHidden = group.any((file) => file.isHidden);
      final first = group.first;
      final copies = [for (final file in group.skip(1)) file._with(isHidden: isHidden, copyOf: first.entry.id)];
      byId[first.entry.id] = first._with(isHidden: isHidden, copies: copies);
      for (final copy in copies) {
        byId[copy.entry.id] = copy;
      }
    }
    return byId.values.toList();
  }

  static String _own(DrimeEntry entry) => 'drime:${entry.id}';

  /// A second file with the same content, or one Drime has no hash of, gets one of its own.
  static String _checksum(DrimeEntry entry, Set<String> taken) {
    final hash = entry.fileHash;
    if (hash != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      final checksum = toBase64(hash);
      if (taken.add(checksum)) {
        return checksum;
      }
    }
    return _own(entry);
  }

  static String toHex(String base64) =>
      base64Decode(base64).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  static String toBase64(String hex) =>
      base64Encode([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
}

typedef DrimeBackupRequest = ({
  File file,
  String name,
  String? album,
  DateTime taken,

  /// false: [taken] is only when the file was last changed. Drime is not told that it was taken then.
  bool isDated,
  double? latitude,
  double? longitude,
  int? width,
  int? height,
  String? checksum,
});

/// What of Drime this app shows, and where it puts new photos: "Camera uploads" of all phones, like the iPhone app
/// (`DrimeLayout`, `BackupEngine.send`).
class DrimeLibrary {
  /// "Camera uploads"; only the check against the real Drime works in a folder of its own.
  final String root;

  /// Folders of the iPhone app. Copies in them belong to shared albums and go away with those, so they are no backup.
  static const appFolders = {'Fotos', 'HomeRoll Drime', 'Fotos App'};

  /// How long a listing is good for. In the background Drime is listed at most every six hours, as on the iPhone.
  final Duration maxAge;

  /// From this size on a file counts as large, see [proof]
  final int largeFile;
  static const inFront = Duration(minutes: 15);
  static const inBackground = Duration(hours: 6);

  final DrimeApi api;

  /// The devices of the library, and where the photos of this one go
  final DrimeDevices devices;
  final File _cache;

  /// There while [_cache] lacks something this phone did in Drime
  final File _behind;
  final File _kept;
  final Directory _directory;
  final DateTime Function() _now;

  /// Told when photos came, went or changed
  void Function()? changed;

  /// Called when what the app keeps in Drime can't be sent there now; it is tried again with the next listing.
  void Function(Object error)? unsent;

  /// Whether a file is a copy in a shared album. It is no backup and no photo of the library, also not in the trash.
  bool Function(DrimeEntry entry)? isShared;

  /// Done once [isShared] knows the shared albums
  Future<void> Function()? sharedKnown;

  final Map<int, (DrimeEntry, String?)> _files = {};
  final Map<int, (DrimeEntry, String?)> _trash = {};

  /// Moved to the trash (true) or out of it (false) while a listing was on its way, which may not know that yet
  final Map<int, (DrimeEntry, String?, bool?)> _moved = {};

  /// What left this phone because Drime has it (`FreedAsset`)
  Set<int> _freed = {};

  /// Those that Drime says it no longer has. true: nobody deleted them in the app, as far as it can tell
  final Map<int, bool> _gone = {};
  List<DrimeItem>? _all;
  List<DrimeItem>? _items;
  Map<String, int>? _byContent;
  Map<int, DrimeItem>? _byId;
  Map<int, ({DrimeEntry? now, List<DrimeEntry> old})>? _edited;
  DrimeHidden hidden = DrimeHidden();

  /// The newest copy of the list of hidden photos in Drime can't be read.
  bool hiddenBroken = false;
  DrimeNotes notes = DrimeNotes();
  DateTime? _listed;

  /// Counts what the person changed. As long as [_sent] is behind, Drime does not have all of it.
  int _edits = 0;
  int _sent = 0;

  /// Another account since then: what was asked for the last one is not taken over any more.
  int _generation = 0;
  Future<void>? _listing;
  Completer<void>? _readable;
  Timer? _saving;
  Timer? _sharing;
  Future<void> _keeping = Future.value();

  /// Folders files are sent to: "ID of the folder it starts from/path below it", or "ID"
  final Map<String, Future<DrimeEntry>> _folders = {};

  /// Those that are there already, and since when that is known
  final Map<String, ({int id, DateTime since})> _opened = {};

  /// The names that are taken in a folder, also by files on their way
  final Map<int, ({DateTime at, Future<Set<String>> names})> _names = {};

  /// Names of files that are on their way (null) or were sent a moment ago, by the number of the folder. One whose
  /// upload ended without a clear answer stays taken for a while: Drime may have the file.
  final Map<int, Map<String, DateTime?>> _reserved = {};
  DateTime? _lastSent;

  /// Folders as the last listing named them
  Map<int, String> _paths = {};
  final Map<String, Future<DrimeEntry>> _sending = {};
  DrimeTrash? _trashed;

  /// [device]: what this phone is called; earlier versions named its folder like that. [deviceId]: who it is, also after
  /// the app was installed again. [hashes]: what is on it, by the SHA-256 in base64. [isBackupOn]: before devices were
  /// told apart. [phoneDates]: when what is or was on it was taken, by the same key
  DrimeLibrary(
    this.api, {
    required String device,
    String model = '',
    Future<String?> Function()? deviceId,
    Iterable<String> Function()? hashes,
    Map<String, DateTime> Function()? phoneDates,
    bool Function()? isBackupOn,
    required Directory directory,
    this.root = 'Camera uploads',
    this.maxAge = inFront,
    this.largeFile = 1000 * 1000 * 1000,
    DateTime Function()? now,
  }) : devices = DrimeDevices(
         api,
         root: root,
         defaultName: device,
         model: model,
         directory: directory,
         phoneId: deviceId,
         now: now,
       ),
       _cache = File('${directory.path}/library.json'),
       _behind = File('${directory.path}/library.behind'),
       _kept = File('${directory.path}/kept.json'),
       _directory = directory,
       _readPhoneDates = phoneDates,
       _now = now ?? DateTime.now {
    devices
      ..oneByOne = _oneByOne
      ..beforeFolder = _mark
      ..pathOf = ((folder) => _paths[folder])
      ..wasUsed = (folder) async {
        if (isBackupOn?.call() ?? false) {
          return true;
        }
        final own = {...?hashes?.call()};
        return _files.values.any(
          (file) =>
              DeviceFolders.holds(folder, file.$2 ?? '') &&
              (_freed.contains(file.$1.id) || own.contains(_hashOf(file.$1))),
        );
      };
  }

  static String? _hashOf(DrimeEntry entry) => switch (entry.fileHash) {
    final hash? when hash.length == 64 => DrimeItem.toBase64(hash),
    _ => null,
  };

  final Map<String, DateTime> Function()? _readPhoneDates;
  Map<String, DateTime>? _phoneDates;

  Map<String, DateTime> get _hereDates => _phoneDates ??= _readPhoneDates?.call() ?? const {};

  /// Something may be new or gone on the phone.
  void readPhoneDates() {
    final before = _phoneDates;
    _phoneDates = null;
    if (before != null && !const MapEquality<String, DateTime>().equals(before, _hereDates)) {
      _stale();
    }
  }

  /// The phone's own date counts, also after the photo left it: another app may have sent the file without the time it was
  /// taken, or with the local time as if it were UTC, and the photo would jump to another day.
  DateTime takenOf(DrimeItem item) {
    final said = item.taken;
    final here = _hereDates[_hashOf(item.entry)];
    // (the gallery knows whole seconds only)
    return here == null || here.difference(said).inMilliseconds.abs() < 2000 ? said : here;
  }

  /// The photos of the library, each once
  List<DrimeItem> get items => _items ??= files.where((item) => item.copyOf == null).toList();

  /// Every file, also those that are shown as another one with the same content
  List<DrimeItem> get files => _all ??= () {
    final edited = {
      for (final (:now, :old) in _editedFiles.values) ...[?now?.id, for (final entry in old) entry.id],
    };
    bool isPhoto((DrimeEntry, String?) file) => !edited.contains(file.$1.id);
    return _withForms(DrimeItem.build(_files.values.where(isPhoto), _trash.values.where(isPhoto), hidden));
  }();

  /// A file with the name and the moment of a photo that is or was on this phone is another form of it: a JPEG beside the
  /// HEIC, or the version another app edited ("IMG_E1234"). They are one photo, as on the iPhone. Only when Drime has the
  /// photo itself too, and never what this phone had as a file of its own.
  List<DrimeItem> _withForms(List<DrimeItem> files) {
    final here = _hereDates;
    if (here.isEmpty) {
      return files;
    }
    bool isLoose(DrimeItem file) => !file.isTrashed && !file.isMotion && file.copyOf == null;
    final own = <String, List<(DrimeItem, DateTime)>>{};
    String key(DrimeItem file) => '${CatalogRules.stem(file.entry.name)}|${file.isVideo}';
    for (final file in files.where(isLoose)) {
      if (here[_hashOf(file.entry)] case final taken?) {
        (own[key(file)] ??= []).add((file, taken));
      }
    }
    // in another device's folder only beside the photo itself: two phones can use the same name at the same moment
    final folders = devices.folders;
    String? stranger(DrimeItem file) => switch (folders.place(file.folder ?? '')) {
      (:final device, folder: _, isMine: false) => device,
      _ => null,
    };
    final forms = <int, List<DrimeItem>>{};
    for (final file in files.where(isLoose)) {
      final taken = file.entry.capturedAt ?? file.entry.lastModified;
      if (taken == null || here.containsKey(_hashOf(file.entry))) {
        continue;
      }
      final device = stranger(file);
      for (final (photo, moment) in own[key(file)] ?? const <(DrimeItem, DateTime)>[]) {
        if (CatalogRules.sameMoment(moment, taken) && (device == null || device == stranger(photo))) {
          (forms[photo.entry.id] ??= []).add(file);
          break;
        }
      }
    }
    return DrimeItem._join(files, forms);
  }

  /// Photo → its edited picture, and those of earlier edits that are still there. They are not photos of their own, as
  /// long as the photo itself is in Drime.
  Map<int, ({DrimeEntry? now, List<DrimeEntry> old})> get _editedFiles => _edited ??= () {
    final notes = this.notes.editedFiles;
    if (notes.isEmpty) {
      return const <int, ({DrimeEntry? now, List<DrimeEntry> old})>{};
    }
    final byHash = {
      for (final (entry, _) in [..._files.values, ..._trash.values]) ?entry.fileHash: entry,
    };
    final found = <int, ({DrimeEntry? now, List<DrimeEntry> old})>{};
    for (final (:photo, :hash, :file) in notes) {
      // (a file that was moved or sent again has another entry)
      if (entry(photo) ?? byHash[hash] case final of?) {
        final now = entry(file.entry) ?? byHash[file.hash];
        found[of.id] = (
          now: now?.id == of.id ? null : now,
          old: [
            for (final id in file.old)
              if (id != of.id && id != now?.id) ?entry(id),
          ],
        );
      }
    }
    return found;
  }();

  /// The edited picture of a photo in Drime
  DrimeEntry? editedFile(int id) => _editsOf(id).map((edit) => edit.now).nonNulls.firstOrNull;

  /// Those of earlier edits
  List<DrimeEntry> oldEditedFiles(int id) => [for (final edit in _editsOf(id)) ...edit.old];

  /// (the edit may have been made while another file with the same content stood for the photo)
  Iterable<({DrimeEntry? now, List<DrimeEntry> old})> _editsOf(int id) => _editedFiles.isEmpty
      ? const []
      : [id, ...?file(id)?.copies.map((copy) => copy.entry.id)].map((id) => _editedFiles[id]).nonNulls;

  /// The photo that shows this file: itself, or another one with the same content
  DrimeItem? item(int id) => switch (file(id)) {
    DrimeItem(:final copyOf?) => file(copyOf),
    final item => item,
  };

  DrimeItem? file(int id) => (_byId ??= {for (final item in files) item.entry.id: item})[id];

  /// The photo that a member of an album stands for. A file that was deleted and sent again has another number, but the
  /// same content.
  int _standsFor(DrimeSet set, int id) {
    final known = file(id);
    if (known != null && !known.isTrashed) {
      return known.copyOf ?? id;
    }
    return withContent(set.hashOf(id) ?? entry(id)?.fileHash)?.entry.id ?? id;
  }

  /// The photo with this content (its SHA-256, in hex) that is not deleted
  DrimeItem? withContent(String? hash) {
    final byContent = _byContent ??= {
      for (final item in items.reversed)
        if (!item.isTrashed && !item.isMotion) ?item.entry.fileHash: item.entry.id,
    };
    final id = byContent[hash];
    return id == null ? null : file(id);
  }

  /// The photos in an album or stack. What was said last about a photo counts, under whichever number.
  Set<int> membersOf(DrimeSet set) {
    final said = <int, (double, bool)>{};
    for (final (:entry, :isIn, :at) in set.said) {
      final photo = _standsFor(set, entry);
      final last = said[photo];
      if (last == null || at > last.$1 || at == last.$1 && !isIn) {
        said[photo] = (at, isIn);
      }
    }
    return {
      for (final MapEntry(key: photo, value: (_, isIn)) in said.entries)
        if (isIn) photo,
    };
  }

  int? coverOf(DrimeSet set) => switch (set['cover']) {
    final num id => _standsFor(set, id.toInt()),
    _ => null,
  };

  /// Only inside of [edit]
  void setMember(String kind, String id, int entry, bool isIn, DateTime now) {
    final set = notes.set(kind, id);
    var last = 0.0;
    for (final said in set?.said ?? const <DrimeSaid>[]) {
      if (_standsFor(set!, said.entry) == _standsFor(set, entry)) {
        last = max(last, said.at);
      }
    }
    notes.setMember(kind, id, entry, isIn, now, hash: this.entry(entry)?.fileHash, last: last);
  }

  DrimeEntry? entry(int id) => (_files[id] ?? _trash[id])?.$1;

  void _stale() {
    _edited = null;
    _all = null;
    _items = null;
    _byContent = null;
    _byId = null;
  }

  /// [account]: whose library it is, as far as known
  Future<void> load([int? account]) async {
    await _load();
    await devices.load(account ?? (isKnown ? 0 : null));
  }

  Future<void> _load() async {
    try {
      final json = jsonDecode(await _kept.readAsString()) as Map<String, dynamic>;
      hidden = DrimeHidden.read([(id: 0, json: json['hidden'] as Map<String, dynamic>, written: 0)]);
      notes = DrimeNotes(json['notes'] as Map<String, dynamic>);
      // (files of earlier versions don't say it)
      _edits = _sent + (json['isSent'] == true ? 0 : 1);
    } on FileSystemException {
      // nothing kept yet
    } catch (_) {
      // damaged. Which photos are hidden is not known then: nothing is shown before Drime has said so.
      hidden = DrimeHidden();
      notes = DrimeNotes();
      await _kept.rename('${_kept.path}.bad');
      return;
    }
    try {
      final json = jsonDecode(await _cache.readAsString()) as Map<String, dynamic>;
      if (json['version'] != 2) {
        return;
      }
      for (final (map, name) in [(_files, 'files'), (_trash, 'trash')]) {
        for (final file in json[name] as List) {
          final entry = DrimeEntry.fromJson((file as List).first as Map<String, dynamic>);
          map[entry.id] = (entry, file.last as String?);
        }
      }
      _freed = {...?(json['freed'] as List?)?.cast<int>()};
      (json['gone'] as Map?)?.forEach((id, isLost) => _gone[int.parse(id as String)] = isLost == true);
      _listed = DateTime.fromMillisecondsSinceEpoch(json['listed'] as int);
      if (_behind.existsSync()) {
        outdate();
      }
      _stale();
    } on FileSystemException {
      return;
    } catch (_) {
      _files.clear();
      _trash.clear();
      _freed = {};
      _gone.clear();
      _listed = null;
    }
  }

  static Future<void> _write(File file, Object json) async {
    final partial = File('${file.path}.new');
    await partial.writeAsString(jsonEncode(json), flush: true);
    await partial.rename(file.path);
  }

  Future<void> _save() async {
    final listed = _listed;
    if (listed == null) {
      return;
    }
    List<Object?> list(Map<int, (DrimeEntry, String?)> files) => [
      for (final (entry, folder) in files.values) [entry.toJson(), folder],
    ];
    await _write(_cache, {
      'version': 2,
      'listed': listed.millisecondsSinceEpoch,
      'files': list(_files),
      'trash': list(_trash),
      'freed': _freed.toList(),
      'gone': {for (final MapEntry(:key, :value) in _gone.entries) '$key': value},
    });
    if (_saving == null && _behind.existsSync()) {
      await _behind.delete();
    }
  }

  /// During a backup a file is added every moment, and a big library is several megabytes: written at most every ten
  /// seconds. What a killed app did not write, the next listing finds again: [_behind] makes it the first thing the app
  /// does. Until then new photos would count as deleted in Drime.
  void _saveSoon() {
    if (_saving != null) {
      return;
    }
    try {
      _behind.createSync();
    } on FileSystemException {
      // the listing is made again in time anyway
    }
    _saving = Timer(const Duration(seconds: 10), () {
      _saving = null;
      unawaited(_save().catchError((_) {}, test: (error) => error is FileSystemException));
    });
  }

  bool _isClosed = false;

  Future<void> close() async {
    _isClosed = true;
    _sharing?.cancel();
    if (_saving case final timer?) {
      timer.cancel();
      _saving = null;
      await _save();
    }
    await _keeping;
  }

  /// Something the person changed is not in Drime yet.
  bool get hasUnsent => _edits != _sent && !(hidden.isEmpty && notes.isEmpty);

  /// Whether anything of the library in Drime is known here
  bool get isListed => _listed != null || _files.isNotEmpty;

  /// Whether this phone knows anything of an account
  bool get isKnown => _listed != null || _files.isNotEmpty || !hidden.isEmpty || !notes.isEmpty;

  File _asideOf(int account) => File('${_directory.path}/kept-$account.json');

  /// Forgets the account. What it changed and Drime does not have yet is put aside for [account], until that one signs in
  /// again ([adopt]): a hidden photo would come to light otherwise. It is never shown or sent for anybody else.
  Future<void> clear({int? account}) async {
    _generation++;
    _saving?.cancel();
    _sharing?.cancel();
    _saving = _sharing = null;
    await _keeping.catchError((_) {}, test: (error) => error is FileSystemException);
    if (account != null && hasUnsent) {
      await _takeBack(account);
      await _write(_asideOf(account), {'library': devices.library, 'hidden': hidden.toJson(), 'notes': notes.toJson()});
    }
    _files.clear();
    _trash.clear();
    _moved.clear();
    _freed = {};
    _gone.clear();
    _forgetFolders();
    _paths = {};
    _stale();
    _listed = null;
    _trashed = null;
    _listing = null;
    _readable = null;
    hidden = DrimeHidden();
    hiddenBroken = false;
    notes = DrimeNotes();
    _sent = _edits;
    for (final file in [_cache, _behind, _kept]) {
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }

  void _forgetFolders() {
    _folders.clear();
    _opened.clear();
    _names.clear();
    _reserved.clear();
  }

  /// Adds what [clear] put aside for this account and this library; the later change counts, as between two phones.
  /// true: there was some
  Future<bool> _takeBack(int account) async {
    try {
      final json = jsonDecode(await _asideOf(account).readAsString()) as Map<String, dynamic>;
      if ((json['library'] ?? 0) != devices.library) {
        return false;
      }
      hidden.merge(DrimeHidden.read([(id: 0, json: json['hidden'] as Map<String, dynamic>, written: 0)]));
      notes.merge(json['notes'] as Map<String, dynamic>);
      return true;
    } on FileSystemException {
      return false;
    } catch (error) {
      // damaged: it must not be in the way of signing in
      Logger('Drime').warning('What was changed here is damaged, and set aside: ${errorKind(error)}');
      await _asideOf(account).rename('${_asideOf(account).path}.bad');
      return false;
    }
  }

  /// After signing in: what this account changed here before, and Drime does not have yet, goes there with the next
  /// listing.
  Future<void> adopt(int account) async {
    if (await _takeBack(account)) {
      _edits++;
      _stale();
      await _keep();
      await _asideOf(account).delete();
    }
  }

  // What the app keeps in Drime

  DrimeKeptFile get _hiddenFile => DrimeKeptFile(api, DrimeHidden.file, DrimeHidden.isFile);
  DrimeKeptFile get _notesFile => DrimeKeptFile(api, DrimeNotes.file, DrimeNotes.isFile);

  /// On this phone at once, one after the other
  Future<void> _keep() => _keeping = _keeping
      .catchError((_) {}, test: (error) => error is FileSystemException)
      .then((_) => _write(_kept, {'hidden': hidden.toJson(), 'notes': notes.toJson(), 'isSent': !hasUnsent}));

  /// [change]s what the person says about photos: on this phone now, in Drime a moment later.
  Future<void> edit(void Function(DateTime now) change) async {
    change(_now());
    notes.learn((id) => entry(id)?.fileHash);
    _edits++;
    _stale();
    await _keep();
    changed?.call();
    _sharing?.cancel();
    if (_isClosed) {
      return;
    }
    _sharing = Timer(const Duration(seconds: 2), () => unawaited(share()));
  }

  /// Reads what other phones wrote and writes what they don't know yet.
  Future<void> share() async {
    if (hidden.isEmpty && notes.isEmpty) {
      return;
    }
    final generation = _generation;
    try {
      final hasNews = await _oneByOne(() async {
        _check(generation);
        final top = await api.folder(root, null);
        return _exchange(top, await api.children(top), generation);
      });
      if (hasNews) {
        changed?.call();
      }
    } on DrimeException catch (error) {
      unsent?.call(error);
    }
  }

  Future<void> _exchanging = Future.value();

  /// Reading and writing the lists must not overlap: each would replace what it read, and two copies would be left.
  Future<T> _oneByOne<T>(Future<T> Function() work) {
    final result = _exchanging.then((_) => work());
    _exchanging = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _check(int generation) {
    if (generation != _generation) {
      throw const DrimeException(0, 'The sign-in has changed.');
    }
  }

  /// true: another phone had news
  Future<bool> _exchange(DrimeEntry top, List<DrimeEntry> children, int generation) async {
    final lists = await _hiddenFile.read(children);
    final notesRead = await _notesFile.read(children);
    _check(generation);
    // The older copies and what this phone knows count then: the backup must not stop for good because of one small file.
    // It is left where it is, and the locked folder says so.
    hiddenBroken = lists.broken;
    final edits = _edits;
    final theirs = DrimeHidden.read(lists.copies);
    var news = hidden.merge(theirs);
    for (final copy in notesRead.copies) {
      news = notes.merge(copy.json) || news;
    }
    if (news) {
      _stale();
      await _keep();
    }
    if (!hidden.isEmpty && (lists.copies.length != 1 || theirs.merge(hidden))) {
      await _hiddenFile.write(hidden.toJson(), top, lists.copies);
      _check(generation);
      hiddenBroken = false;
    }
    final copies = notesRead.copies;
    if (notes.isReadOnly) {
      // written by a later version of the app
    } else if (!notes.isEmpty && (copies.length != 1 || DrimeNotes(copies.single.json).merge(notes.toJson()))) {
      await _notesFile.write(notes.toJson(), top, copies);
    } else if (devices.mine?.hasFolder ?? false) {
      await _mark(top, children);
    }
    _check(generation);
    if (_sent < edits) {
      _sent = edits;
      await _keep();
    }
    return news;
  }

  /// An iPhone that is set up new takes over the only folder it finds in "Camera uploads", unless this file says that
  /// there is an Android phone. So it is there before the folder of this phone, even with nothing in it.
  Future<void> _mark(DrimeEntry top, List<DrimeEntry> children) async {
    if (!notes.isReadOnly && !children.any((entry) => !entry.isFolder && DrimeNotes.isFile(entry.name))) {
      await _notesFile.write(notes.toJson(), top, const []);
    }
  }

  bool get isFresh {
    final listed = _listed;
    return listed != null && _now().difference(listed) < maxAge;
  }

  /// The next [refresh] looks for what is new, however long ago the last one was.
  void outdate() {
    if (_listed != null) {
      _listed = DateTime.utc(1970);
    }
  }

  Future<void> refresh({bool force = false}) {
    if (!force && isFresh) {
      return Future.value();
    }
    if (_listing case final listing?) {
      return listing;
    }
    late final Future<void> listing;
    listing = _list().whenComplete(() {
      if (identical(_listing, listing)) {
        _listing = null;
      }
    });
    return _listing = listing;
  }

  /// For showing the library. The very first listing of a big one takes minutes: what is known so far is enough then,
  /// and [changed] tells of the rest as it comes. Not before the hidden photos are known.
  Future<void> ready() {
    if (_listed != null || _listing == null && isFresh) {
      return refresh();
    }
    final readable = _readable ??= Completer<void>();
    unawaited(
      refresh().then(
        (_) => readable.isCompleted ? null : readable.complete(),
        onError: (Object error, StackTrace stack) {
          if (identical(_readable, readable)) {
            _readable = null;
          }
          if (!readable.isCompleted) {
            readable.completeError(error, stack);
          }
        },
      ),
    );
    return readable.future;
  }

  /// Every photo and video below "Camera uploads", folder by folder. Except for the very first time, nothing changes here
  /// until all of it is known.
  Future<void> _list() async {
    final generation = _generation;
    final isFirst = _listed == null;
    final found = <int, (DrimeEntry, String?)>{};
    final before = _files.keys.toSet();
    final start = _now();
    final paths = <int, String>{};
    _moved.clear();
    final inTrash = api.trashed();
    unawaited(inTrash.then((_) {}, onError: (_) {}));
    final top = await api.findFolder(root, null);
    final seen = <int>{?top?.id};
    final queue = <LibraryFolder>[];
    void sort(List<DrimeEntry> children, String path) {
      for (final entry in children) {
        if (entry.isFolder) {
          if (seen.add(entry.id)) {
            final below = path.isEmpty ? entry.name : '$path/${entry.name}';
            paths[entry.id] = below;
            queue.add((entry: entry, path: below));
          }
        } else if (DrimeMedia.isMedia(entry)) {
          found[entry.id] = (entry, path);
        }
      }
    }

    final places = await _oneByOne(() async {
      final children = top == null ? const <DrimeEntry>[] : await api.children(top);
      if (top != null) {
        if (await _exchange(top, children, generation)) {
          changed?.call();
        }
        await devices.meet(top, children);
        sort(children, '');
      }
      return devices.places(top, children);
    });
    for (final place in places) {
      // (if one can't be read now, the listing fails: with less than all folders photos would vanish from the app)
      if (!seen.contains(place.id)) {
        if (await devices.locate(place.id) case (:final folder, names: _)? when seen.add(folder.entry.id)) {
          paths[folder.entry.id] = folder.path;
          queue.add(folder);
        }
      }
    }
    void show() {
      _check(generation);
      if (isFirst) {
        _files.addAll(found);
        _stale();
        final readable = _readable;
        if (readable != null && !readable.isCompleted) {
          readable.complete();
        }
        changed?.call();
      }
    }

    show();
    while (queue.isNotEmpty) {
      final batch = queue.take(8).toList();
      queue.removeRange(0, batch.length);
      final lists = await Future.wait(batch.map((folder) => api.children(folder.entry)));
      for (final (index, list) in lists.indexed) {
        sort(list, batch[index].path);
      }
      show();
    }
    final trashed = await inTrash;
    _check(generation);
    // known to hold a photo of this phone, or sent while the folders were being read
    for (final file in _files.values) {
      final id = file.$1.id;
      if ((file.$2 == null && !_freed.contains(id) || !before.contains(id)) && !trashed.containsKey(id)) {
        found.putIfAbsent(id, () => file);
      }
    }
    await _findMoved(found, trashed.keys.toSet());
    _check(generation);
    final folders = {
      for (final (entry, folder) in _files.values) entry.id: folder,
      for (final (entry, folder) in _trash.values) entry.id: folder,
    };
    final trash = <int, (DrimeEntry, String?)>{
      for (final entry in trashed.values)
        if (!entry.isFolder && DrimeMedia.isMedia(entry) && !(isShared?.call(entry) ?? false))
          entry.id: (
            entry.deletedAt == null
                ? entry.copyWith({'deleted_at': (_trash[entry.id]?.$1.deletedAt ?? _now().toUtc()).toIso8601String()})
                : entry,
            folders[entry.id],
          ),
    };
    _moved.forEach((id, file) {
      found.remove(id);
      trash.remove(id);
      if (file.$3 case final toTrash?) {
        (toTrash ? trash : found)[id] = (file.$1, file.$2);
      }
    });
    _files
      ..clear()
      ..addAll(found);
    _trash
      ..clear()
      ..addAll(trash);
    _stale();
    _paths = paths;
    _dropFolders(seen, start);
    _listed = _now();
    await _save();
    if (notes.learn((id) => entry(id)?.fileHash)) {
      _edits++;
      await _keep();
    }
    if (isFirst) {
      changed?.call();
    }
  }

  /// Tells which photos left this phone because Drime has them. They stay in the library wherever their file is moved in
  /// Drime.
  Future<void> setFreed(Set<int> ids) async {
    if (ids.length == _freed.length && ids.containsAll(_freed)) {
      return;
    }
    _freed = ids;
    _gone.removeWhere((id, _) => !ids.contains(id));
    bool isKnown(int id) => _files.containsKey(id) || _trash.containsKey(id) || _gone.containsKey(id);
    if (_listed != null && !ids.every(isKnown)) {
      await refresh(force: true);
      changed?.call();
    } else {
      _saveSoon();
    }
  }

  /// Photos that left this phone and that Drime does not have any more, although nobody deleted them here
  Set<int> get lost => {
    for (final MapEntry(:key, :value) in _gone.entries)
      if (value) key,
  };

  /// All photos that left this phone and that Drime does not have any more, whether the person knows about them or not,
  /// without hidden ones
  Set<int> get gone => {
    for (final id in _gone.keys)
      if (!hidden.hidesEntry(id)) id,
  };

  /// Whether a picture that belongs to no photo here is certain not to be a hidden one
  bool get knowsAll =>
      _listed != null &&
      !hiddenBroken &&
      hidden.entries.every((id) => _files.containsKey(id) || _trash.containsKey(id));

  /// The person knows about them.
  void forgetLost() {
    _gone.updateAll((_, _) => false);
    _saveSoon();
  }

  /// The files of [_freed] photos that are in none of the folders of the library: Drime is asked for each of them. Who
  /// tidies up there often moves many into one folder, so the others are looked for beside the first.
  Future<void> _findMoved(Map<int, (DrimeEntry, String?)> found, Set<int> trashed) async {
    bool isMissing(int id) => !found.containsKey(id) && !trashed.contains(id) && !_moved.containsKey(id);
    // an edited picture is moved with its photo
    final edited = {
      for (final (:photo, hash: _, :file) in notes.editedFiles)
        if (_freed.contains(photo) && file.entry > 0) file.entry,
    };
    _gone.removeWhere((id, _) => found.containsKey(id));
    final missing = {..._freed, ...edited}.where((id) => isMissing(id) && !_gone.containsKey(id)).toSet();
    final seen = <int?>{};
    while (missing.isNotEmpty) {
      final id = missing.first;
      missing.remove(id);
      final DrimeEntry entry;
      try {
        entry = await api.entry(id);
      } on DrimeException catch (error) {
        if (error.status != 404 && error.status != 403) {
          rethrow;
        }
        if (_freed.contains(id)) {
          // one that lay in the trash was deleted for good, and one that was never listed may be gone for long
          _gone[id] = _files.containsKey(id);
        }
        continue;
      }
      if (entry.deletedAt != null) {
        continue;
      }
      found[id] = (entry, null);
      final parent = entry.parentId;
      if (!seen.add(parent)) {
        continue;
      }
      try {
        for (final other in await api.children(parent == null ? null : await api.entry(parent))) {
          final isMotion =
              !DrimeMedia.isVideo(entry) &&
              DrimeMedia.isVideo(other) &&
              other.size <= CatalogRules.motionLimit &&
              CatalogRules.stem(entry.name) == CatalogRules.stem(other.name);
          if (missing.remove(other.id) || isMotion) {
            found.putIfAbsent(other.id, () => (other, null));
          }
        }
      } on DrimeException catch (error) {
        // (the folder of somebody else: only the file itself can be seen)
        if (error.status != 404 && error.status != 403) {
          rethrow;
        }
      }
    }
  }

  // Trash

  /// A Live Photo goes and comes as a whole, and a photo with its edited picture and the other files with its content.
  List<(DrimeEntry, String?)> _whole(
    Iterable<int> ids,
    Map<int, (DrimeEntry, String?)> from, {
    bool withCopies = true,
  }) => [
    for (final id in {
      for (final id in ids)
        for (final one in [id, if (withCopies) ...?file(id)?.copies.map((copy) => copy.entry.id)]) ...[
          one,
          ?file(one)?.motionId,
          if (withCopies) ?editedFile(one)?.id else ?_editedFiles[one]?.now?.id,
        ],
    })
      ?from[id],
  ];

  /// To Drime's trash. Nothing else is ever done to a photo that is not there yet. Without [withCopies] other files with
  /// the same content stay, and the photo with them.
  Future<void> trash(Iterable<int> ids, {bool withCopies = true}) async {
    final files = _whole(ids, _files, withCopies: withCopies);
    await api.trash(files.map((file) => file.$1.id));
    if (withCopies) {
      for (final id in ids) {
        if (file(id)?.copies case final copies? when copies.isNotEmpty) {
          _wentAlong[id] = [for (final copy in copies) copy.entry.id];
        }
      }
    }
    final time = _now().toUtc().toIso8601String();
    for (final (entry, folder) in files) {
      final gone = entry.copyWith({'deleted_at': time});
      _files.remove(entry.id);
      _trash[entry.id] = (gone, folder);
      _moved[entry.id] = (gone, folder, true);
      // the name is free again
      unawaited(
        _names[entry.parentId]?.names.then((names) => names.remove(entry.name.toLowerCase()), onError: (_) => false),
      );
    }
    _trashed = null;
    _stale();
    changed?.call();
    _saveSoon();
  }

  /// Photo → its copies and other forms that went to the trash with it
  final Map<int, List<int>> _wentAlong = {};

  Future<void> restore(Iterable<int> ids) async {
    final files = _whole([
      for (final id in ids) ...[id, ...?_wentAlong[id]],
    ], _trash);
    await api.restore(files.map((file) => file.$1.id));
    for (final (entry, folder) in files) {
      final back = entry.copyWith(const {'deleted_at': null});
      unawaited(
        _names[entry.parentId]?.names.then((names) => names.add(entry.name.toLowerCase()), onError: (_) => false),
      );
      _trash.remove(entry.id);
      // one whose folder is not known comes with the next listing, if it belongs to the library
      if (folder != null) {
        _files[entry.id] = (back, folder);
        _moved[entry.id] = (back, folder, false);
      } else {
        _moved[entry.id] = (back, null, null);
        _listed = _listed == null ? null : DateTime.fromMillisecondsSinceEpoch(0);
      }
    }
    _trashed = null;
    _stale();
    changed?.call();
    _saveSoon();
  }

  /// For good, and only what lies in the trash.
  Future<void> erase(Iterable<int> ids) async {
    final files = _whole(ids, _trash);
    if (files.isEmpty) {
      return;
    }
    try {
      await api.erase([for (final (entry, _) in files) entry]);
    } on DrimeException catch (error) {
      if (error.status == 409) {
        // the trash is not what was shown: the person decides again once the app has read it anew
        unawaited(refresh(force: true).then((_) => changed?.call(), onError: (_) {}));
      }
      rethrow;
    }
    for (final (entry, folder) in files) {
      _trash.remove(entry.id);
      _moved[entry.id] = (entry, folder, null);
    }
    _stale();
    changed?.call();
    _saveSoon();
  }

  void _add(DrimeEntry entry, String? folder) {
    _files[entry.id] = (entry, folder);
    _stale();
    changed?.call();
  }

  // Backup

  /// An album title as a Drime folder name
  static String folderName(String title) => LocationRules.folderName(title);

  Future<DrimeEntry> _open(String key, Future<DrimeEntry> Function() find) {
    final known = _folders[key];
    if (known != null) {
      return known;
    }
    final folder = find();
    _folders[key] = folder;
    unawaited(
      folder.then(
        (entry) {
          if (identical(_folders[key], folder)) {
            _opened[key] = (id: entry.id, since: _now());
          }
        },
        onError: (_) {
          // (its failed future must not be the answer here)
          unawaited(_folders.remove(key));
        },
      ),
    );
    return folder;
  }

  /// Folder in folder below [start]; those that are missing are made.
  Future<DrimeEntry> _below(DrimeEntry start, List<String> parts) => parts.isEmpty
      ? Future.value(start)
      : _open('${start.id}/${parts.join('/')}', () async {
          return api.folder(parts.last, await _below(start, parts.sublist(0, parts.length - 1)));
        });

  /// Other devices, Drime's app and its website put files there as well.
  static const _namesAge = Duration(minutes: 15);

  Future<Set<String>> _namesIn(DrimeEntry folder) {
    final now = _now();
    if (_names[folder.id] case final known? when now.difference(known.at) < _namesAge) {
      return known.names;
    }
    final reserved = _reserved[folder.id];
    // (sent before this reading: it is in the list, or never arrived)
    reserved?.removeWhere((_, sent) => sent != null && now.difference(sent) > const Duration(minutes: 2));
    final names = api
        .children(folder)
        .then((all) => {for (final child in all) child.name.toLowerCase(), ...?_reserved[folder.id]?.keys});
    _names[folder.id] = (at: now, names: names);
    unawaited(
      names.then(
        (_) {},
        onError: (_) {
          if (identical(_names[folder.id]?.names, names)) {
            _names.remove(folder.id);
          }
        },
      ),
    );
    return names;
  }

  /// Folders that a listing begun at [start] did not find any more are looked for anew. (One made since then may be
  /// missing in it, and must keep the names of files that are on their way.)
  void _dropFolders(Set<int> seen, DateTime start) {
    _opened.removeWhere((key, folder) {
      final isGone = !seen.contains(folder.id) && folder.since.isBefore(start);
      if (isGone) {
        unawaited(_folders.remove(key));
        _names.remove(folder.id);
      }
      return isGone;
    });
  }

  /// A name not yet taken in the folder: Drime would store a new version of the other file.
  static String available(String name, Set<String> taken) {
    final dot = name.lastIndexOf('.');
    final stem = dot <= 0 ? name : name.substring(0, dot);
    final extension = dot <= 0 ? '' : name.substring(dot);
    var free = name;
    for (var n = 1; !taken.add(free.toLowerCase()); n++) {
      free = '$stem ($n)$extension';
    }
    return free;
  }

  /// Sends a file to Drime unless its content is already there, and returns the file in Drime that holds it.
  ///
  /// [instead]: a hidden item that did not hold this file when it was compared. A copy that Drime names now is compared as
  /// well then, and one that differs is not taken for it. What is sent is hidden, too.
  /// [beside]: the photo this is a later version of. It goes into the same folder, see [_besides].
  Future<DrimeEntry> backUp(
    DrimeBackupRequest request, {
    void Function(int sent, int total)? progress,
    int? instead,
    DrimeItem? beside,
  }) async {
    final size = await request.file.length();
    final hash = (await sha256.bind(request.file.openRead()).first).toString();
    final expected = request.checksum;
    if (expected != null && expected != DrimeItem.toBase64(hash)) {
      throw const DrimeException(409, 'The file changed after it was checked. It is tried again with the next backup.');
    }
    while (true) {
      final running = _sending[hash];
      if (running == null) {
        break;
      }
      try {
        return await running;
      } on DrimeException catch (error) {
        // whoever sent it gave up: that says nothing about this one
        if (error.status != DrimeException.cancelled) {
          rethrow;
        }
      }
    }
    final sending = instead == null
        ? _send(request, hash, size, progress, beside: beside)
        : _sendAgain(instead, request, hash, size, progress);
    _sending[hash] = sending;
    try {
      return await sending;
    } finally {
      unawaited(_sending.remove(hash));
    }
  }

  Future<DrimeEntry> _sendAgain(
    int instead,
    DrimeBackupRequest request,
    String hash,
    int size,
    void Function(int sent, int total)? progress,
  ) async {
    if ((await _readTrash()).ids.contains(instead)) {
      throw const DrimeException(410, 'This photo was deleted in Drime.');
    }
    final sent = await _send(request, hash, size, progress, isCompared: true);
    if (!hidden.hides(sent)) {
      await edit((now) => hidden.set(sent, true, now));
    }
    return sent;
  }

  Future<DrimeEntry> _send(
    DrimeBackupRequest request,
    String hash,
    int size,
    void Function(int sent, int total)? progress, {
    bool isCompared = false,
    DrimeItem? beside,
  }) async {
    // Another listing is not waited for: Drime is asked about each file, and the names in its folder are read anew.
    if (_listed == null) {
      await refresh();
    }
    final known = await _existing(hash) ?? await _unhashed(request.name, hash, size);
    if (known != null && (!isCompared || await _holds(known, hash))) {
      progress?.call(size, size);
      return known;
    }
    if (await _besides(beside) case final folder?) {
      return _upload(request, folder, hash, size, progress);
    }
    final base = await devices.claim();
    final order = await devices.sortIn(base.entry);
    final sub = LocationRules.below(order, album: request.album ?? '', taken: request.taken.toLocal());
    final folder = (entry: await _below(base.entry, sub), path: [base.path, ...sub].join('/'));
    return _upload(request, folder, hash, size, progress);
  }

  /// Sends the edited picture of a photo, next to it. Among the files of another device nothing is added: then it goes
  /// into the folder of this one. Named as the iPhone app does it (`BackupEngine.editedName`).
  Future<DrimeEntry> sendEdited(DrimeItem of, DrimeBackupRequest request) async {
    final hash = (await sha256.bind(request.file.openRead()).first).toString();
    final folder = await _besides(of) ?? await devices.claim();
    final entry = await _upload(request, folder, hash, await request.file.length(), null);
    if (!await _holds(entry, hash)) {
      throw const DrimeException(0, 'Drime did not store the edited picture. It is sent again later.');
    }
    return entry;
  }

  /// The folder a photo lies in. null: it is not one of this device.
  Future<LibraryFolder?> _besides(DrimeItem? item) async {
    final (own, path, parent) = (devices.ownFolder, item?.folder, item?.entry.parentId);
    return own != null && path != null && parent != null && DeviceFolders.holds(own, path)
        ? (entry: await _open('$parent', () => api.entry(parent)), path: path)
        : null;
  }

  static String editedName(String original, [String extension = 'jpg']) {
    final dot = original.lastIndexOf('.');
    final stem = dot <= 0 ? original : original.substring(0, dot);
    return stem.startsWith('IMG_') ? 'IMG_E${stem.substring(4)}.$extension' : '${stem}_edited.$extension';
  }

  Future<DrimeEntry> _upload(
    DrimeBackupRequest request,
    LibraryFolder folder,
    String hash,
    int size,
    void Function(int sent, int total)? progress,
  ) async {
    if (_lastSent case final last? when _now().difference(last) > const Duration(minutes: 1)) {
      // another run
      _names.clear();
    }
    _lastSent = _now();
    final names = await _namesIn(folder.entry);
    final name = available(request.name, names);
    final reserved = _reserved[folder.entry.id] ??= {};
    reserved[name.toLowerCase()] = null;
    final DrimeEntry entry;
    try {
      entry = await api.upload((
        file: request.file,
        name: name,
        size: size,
        mime: DrimeMedia.mime(name),
        parentId: folder.entry.id,
        sha256: hash,
        lastModified: request.taken,
      ), progress: (sent) => progress?.call(sent, size));
    } catch (error) {
      // (without an answer Drime may have it all the same)
      if (error is DrimeException && !const {0, 408, 502, 504, 524}.contains(error.status)) {
        names.remove(name.toLowerCase());
        reserved.remove(name.toLowerCase());
      }
      rethrow;
    } finally {
      _lastSent = _now();
      reserved.updateAll((key, sent) => key == name.toLowerCase() ? _lastSent : sent);
    }
    final stored = DrimeEntry(
      id: entry.id,
      name: entry.name.isEmpty ? name : entry.name,
      type: entry.type,
      hash: entry.hash,
      parentId: folder.entry.id,
      size: size,
      fileHash: hash,
      mime: entry.mime ?? DrimeMedia.mime(name),
      capturedAt: request.isDated ? request.taken.toUtc() : null,
      lastModified: request.taken.toUtc(),
      createdAt: entry.createdAt,
      thumbnail: entry.thumbnail,
    );
    _add(stored, folder.path);
    _saveSoon();
    try {
      // Drime reads no EXIF from files that arrive this way: date and place for its own timeline and map
      await api.setMetadata(
        entry.id,
        lastModified: request.taken,
        exif: {
          if (request.isDated) 'DateTimeOriginal': request.taken.toUtc().toIso8601String(),
          if (request.latitude != null && request.longitude != null) ...{
            'latitude': request.latitude,
            'longitude': request.longitude,
          },
          if ((request.width ?? 0) > 0 && (request.height ?? 0) > 0) ...{
            'ImageWidth': request.width,
            'ImageHeight': request.height,
          },
        },
      );
    } on DrimeException {
      return stored;
    }
    return stored;
  }

  /// The same content anywhere in the Drive, except in the trash and in shared albums
  Future<DrimeEntry?> _existing(String hash) async {
    final entry = await api.existing(hash);
    if (entry == null ||
        _editedFiles.values.any((files) => [?files.now, ...files.old].any((file) => file.id == entry.id))) {
      // (an edited picture goes with its photo, so it is no backup of a file that is a photo of its own)
      return null;
    }
    if (_files[entry.id] case (final known, _)) {
      return await liesInTrash(known) ? null : known;
    }
    await sharedKnown?.call();
    // (not every answer of Drime names the folder)
    if (await _isAppFile(entry) || await liesInTrash(entry.parentId == null ? await api.entry(entry.id) : entry)) {
      return null;
    }
    final stored = entry.copyWith({'file_hash': hash});
    _add(stored, null);
    _saveSoon();
    return stored;
  }

  /// Uploaded by something that sent no hash: Drime compares its own file, instead of getting it a second time.
  Future<DrimeEntry?> _unhashed(String name, String hash, int size) async {
    final candidates = _files.values
        .where((file) => file.$1.fileHash == null && file.$1.size == size)
        .where((file) => file.$1.name.toLowerCase() == name.toLowerCase())
        .toList();
    for (final (entry, folder) in candidates) {
      if (!await liesInTrash(entry) && await api.verify(entry.id, hash)) {
        final stored = entry.copyWith({'file_hash': hash});
        _add(stored, folder);
        _saveSoon();
        return stored;
      }
    }
    return null;
  }

  Future<bool> isTrashed(int id) async => (await _knownTrash()).ids.contains(id);

  /// The file itself, or a folder it lies in, went there, maybe on another device and since Drime was listed. Throws if
  /// Drime can't be asked about a folder.
  Future<bool> liesInTrash(DrimeEntry entry) async => !await (await _knownTrash()).isOutside(entry);

  Future<DrimeTrash> _knownTrash() async {
    final trash = _trashed;
    return trash == null || _now().difference(trash.at) > const Duration(minutes: 2) ? await _readTrash() : trash;
  }

  Future<DrimeTrash> _readTrash() async {
    final ids = (await api.trashed()).keys.toSet();
    return _trashed = DrimeTrash(_now(), ids, folder: api.entry);
  }

  Future<bool> _isAppFile(DrimeEntry entry) async {
    var current = entry;
    try {
      for (var depth = 0; depth < 20; depth++) {
        if (isShared?.call(current) ?? false) {
          return true;
        }
        final parent = current.parentId ?? (depth == 0 ? (await api.entry(current.id)).parentId : null);
        if (parent == null) {
          return depth > 0 && appFolders.contains(current.name);
        }
        current = await api.entry(parent);
      }
    } on DrimeException catch (error) {
      // a folder this account can't look into is somebody else's
      if (error.status != 403 && error.status != 404) {
        rethrow;
      }
    }
    return true;
  }

  // Proof

  /// Large files that were compared with the checksum of Drime's storage, for when Drime is asked about them again
  final Map<int, ({String sha256, String tag})> _compared = {};

  /// Whether Drime holds this file of the phone, byte for byte. Only then may it be removed from the phone. Returns the
  /// SHA-256 of both, or null.
  ///
  /// Drime reads its own copy for this and compares. A large file takes it minutes, and a very large one too long: its
  /// storage keeps a checksum of what it received, which is made here from the file, so that nothing is loaded. With
  /// [readBack] a large file with no such checksum is loaded and compared here, as Hide does it on Wi-Fi.
  Future<String?> proof(int id, File file, {bool readBack = false}) async {
    final entry = _files[id]?.$1;
    if (entry == null || await liesInTrash(entry) || !file.existsSync()) {
      return null;
    }
    final size = await file.length();
    if (size != entry.size) {
      return null;
    }
    final isLarge = size >= largeFile;
    final stored = isLarge ? await _storedTag(entry) : null;
    final sums = [
      if (stored != null && stored.size == size)
        for (final part in StoredSum.parts(stored.tag, size)) StoredSum(part),
    ];
    final digest = await sha256
        .bind(
          file.openRead().map((bytes) {
            for (final sum in sums) {
              sum.add(bytes);
            }
            return bytes;
          }),
        )
        .first;
    final hash = digest.toString();
    if (stored != null && sums.any((sum) => sum.tag() == stored.tag)) {
      _compared[id] = (sha256: hash, tag: stored.tag);
      return hash;
    }
    return await _holds(entry, hash, readBack: readBack && isLarge) ? hash : null;
  }

  Future<({String tag, int size})?> _storedTag(DrimeEntry entry) async {
    try {
      return await api.storedTag(entry.hash);
    } on DrimeException {
      return null;
    }
  }

  Future<bool> _holds(DrimeEntry entry, String hash, {bool readBack = false}) async {
    try {
      return await api.verify(entry.id, hash);
    } on DrimeException catch (error) {
      if (!const {408, 502, 504, 524}.contains(error.status)) {
        rethrow;
      }
    }
    // Drime can't read a very large file in time
    if (_compared[entry.id] case final known? when known.sha256 == hash) {
      return (await _storedTag(entry))?.tag == known.tag;
    }
    if (!readBack) {
      return false;
    }
    final stored = await sha256.bind(await api.download(entry.hash)).first;
    return stored.toString() == hash;
  }

  /// Whether every original has to stay on this phone because the library is on a cloud this version can't check. Asked in
  /// Drime right before originals leave; it throws if Drime can't be asked, and nothing leaves then either.
  Future<bool> keepsOriginals() async {
    final top = await api.findFolder(root, null);
    if (top == null) {
      return false;
    }
    final copies = <Map<String, dynamic>?>[];
    for (final entry in await api.children(top)) {
      if (entry.isFolder || !SharedLibrary.isFile(entry.name)) {
        continue;
      }
      try {
        final bytes = await (await api.download(entry.hash)).expand((part) => part).toList();
        copies.add(SharedLibrary.read(bytes));
      } on DrimeException catch (error) {
        // listed, but its content is gone
        if (error.status != 404) {
          rethrow;
        }
      }
    }
    return SharedLibrary.holdsOriginals(copies, device: devices.id);
  }

  /// Which of these files Drime still holds, each with the SHA-256 that a [proof] gave: asked right before the ones on the
  /// phone go, because a proof can be hours old by then. The trash is read anew; without it nothing is known, so that
  /// throws. A single file counts as gone if Drime gives no answer about it or about one of the folders it lies in, or if
  /// one of them is in the trash: Drime may not say so of the file itself.
  Future<Set<int>> stillHolds(Map<int, String> hashes) async {
    final trash = await _readTrash();
    final held = <int>{};
    final files = hashes.entries.where((file) => !trash.ids.contains(file.key)).toList();
    var next = 0;
    Future<void> worker() async {
      while (next < files.length) {
        final MapEntry(key: id, value: hash) = files[next++];
        try {
          final entry = await api.entry(id);
          final known = entry.fileHash;
          if (await trash.isOutside(entry) &&
              (known == null ? await _holds(entry, hash) : known.toLowerCase() == hash)) {
            held.add(id);
          }
        } on Exception {
          // stays on the phone
        }
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
    return held;
  }

  /// The address of a small picture can run out: asks Drime for the file's present one.
  Future<DrimeEntry> renewed(int id) async {
    final fresh = await api.entry(id);
    for (final map in [_files, _trash]) {
      if (map[id] case (final known, final folder)) {
        final entry = known.copyWith({'thumbnail_url': fresh.thumbnail});
        map[id] = (entry, folder);
        _stale();
        return entry;
      }
    }
    return fresh;
  }
}
