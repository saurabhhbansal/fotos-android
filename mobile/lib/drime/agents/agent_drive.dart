import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/agents/agent_catalog.dart';
import 'package:immich_mobile/drime/agents/agent_format.dart';
import 'package:immich_mobile/drime/drime_api.dart';

/// The folder in Drime through which the app and the server talk. Only what differs is written, and only files of this
/// folder ever leave it. Its own lists are deleted for good once they are replaced; pictures and changes go to the trash.
class AgentDrive {
  final DrimeApi api;
  final DrimeEntry folder;

  /// For what is on its way
  final Directory temporary;

  const AgentDrive(this.api, this.folder, this.temporary);

  /// The server writes into these.
  Future<void> prepare() async {
    await api.folder(AgentFormat.changesFolder, folder);
    await api.folder(AgentFormat.picturesFolder, folder);
  }

  Future<Uint8List> _read(DrimeEntry entry, int most) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in await api.download(entry.hash)) {
      bytes.add(chunk);
      if (bytes.length > most) {
        break;
      }
    }
    return bytes.takeBytes();
  }

  /// Oldest first
  Future<List<DrimeEntry>> changes() async {
    final changes = await api.findFolder(AgentFormat.changesFolder, folder);
    return changes == null
        ? const []
        : (await api.children(changes)).where((entry) => !entry.isFolder && entry.name.startsWith('chg_')).toList();
  }

  /// Throws [AgentRejected].
  Future<AgentChange> read(DrimeEntry entry) async {
    if (entry.size > AgentFormat.maxChangeBytes) {
      throw AgentRejected(AgentChange.idOf(entry.name), 'The change file is too large.');
    }
    return AgentChange.parse(await _read(entry, AgentFormat.maxChangeBytes), entry.name);
  }

  Future<void> _trash(List<DrimeEntry> entries) async {
    for (var from = 0; from < entries.length; from += 200) {
      await api.trash(entries.skip(from).take(200).map((entry) => entry.id));
    }
  }

  Future<void> remove(List<DrimeEntry> entries) => _trash(entries);

  Future<void> _discard(List<DrimeEntry> old) async {
    await _trash(old);
    final lists = old.where((entry) => entry.parentId == folder.id && AgentFiles.isList(entry.name)).toList();
    if (lists.isNotEmpty) {
      try {
        await api.erase(lists);
      } on DrimeException {
        // they lie in the trash
      }
    }
  }

  /// Everything the app and the server put here goes to the trash.
  Future<void> clear() async {
    final all = await api.children(folder);
    await _trash([
      for (final entry in all)
        if (entry.isFolder
            ? const {AgentFormat.changesFolder, AgentFormat.picturesFolder}.contains(entry.name)
            : AgentFiles.isOurs(entry.name))
          entry,
    ]);
  }

  Future<DrimeEntry> _upload(List<int> bytes, String name, DrimeEntry parent) async {
    await temporary.create(recursive: true);
    final file = File('${temporary.path}/${sha256.convert(utf8.encode('${parent.id} $name'))}');
    await file.writeAsBytes(bytes, flush: true);
    try {
      return await api.upload((
        file: file,
        name: name,
        size: bytes.length,
        mime: 'application/octet-stream',
        parentId: parent.id,
        sha256: sha256.convert(bytes).toString(),
        lastModified: DateTime.now(),
      ));
    } finally {
      await file.delete();
    }
  }

  static List<int> _pack(List<int> bytes) => ZLibEncoder(raw: true, level: 9).convert(bytes);

  static DrimeEntry? _newest(Iterable<DrimeEntry> entries, String prefix) => entries
      .where((entry) => entry.name.startsWith(prefix))
      .fold(null, (best, entry) => best == null || entry.id > best.id ? entry : best);

  Future<void> writeResults(Map<String, Object?> results) async {
    final old = (await api.children(folder)).where((entry) => entry.name.startsWith(AgentFormat.results)).toList();
    final fresh = await _upload(utf8.encode(jsonEncode(results)), '${AgentFormat.results}.json', folder);
    await _discard(old.where((entry) => entry.id != fresh.id).toList());
  }

  /// So many pictures in a row that can't be sent: the rest wait for another time
  static const _failuresInRow = 3;

  /// Writes what is new, then the index, then clears away what it no longer names. Nothing is written if the index would
  /// say the same as [last], its fingerprint, which is returned. `picture`: makes a small one; null: none are made now.
  /// [isUrgent]: the list has to name less, so it goes before any picture. Not complete: pictures are still missing.
  Future<({String print, bool isComplete})> export(
    AgentCatalog catalog, {
    required int generation,
    required DateTime now,
    required String app,
    required String? last,
    required Future<Uint8List?> Function(String item)? picture,
    bool isUrgent = false,
  }) async {
    final known = <String, DrimeEntry>{};
    for (final entry in await api.children(folder)) {
      if (!entry.isFolder) {
        // the later one
        known[entry.name] = entry;
      }
    }
    final pictures = await api.folder(AgentFormat.picturesFolder, folder);
    final there = {
      for (final entry in await api.children(pictures))
        if (!entry.isFolder && entry.name.endsWith('.bin')) entry.id: entry,
    };
    final versions = {for (final row in catalog.rows) row.id: row.version};
    final plan = AgentFiles.pictures(versions, catalog.sharing.pictures, [
      for (final entry in there.values) (id: entry.id, name: entry.name),
    ]);
    final hashes = {for (final MapEntry(:key, :value) in plan.keep.entries) key: there[value]!.hash};
    Future<String> write(String? last) =>
        _write(catalog, generation: generation, now: now, app: app, last: last, pictures: hashes, known: known);

    var print = last;
    var failed = 0;
    var failedInRow = 0;
    if (picture != null && plan.missing.isNotEmpty) {
      // they take a while: the list is there before them
      if (isUrgent || _newest(known.values, AgentFormat.index) == null) {
        print = await write(print);
      }
      for (final id in plan.missing) {
        if (failedInRow == _failuresInRow) {
          break;
        }
        // one that can't be sent does not hold back the list
        try {
          final bytes = await picture(id);
          if (bytes != null && bytes.length <= 200000) {
            hashes[id] = (await _upload(bytes, AgentFiles.pictureName(id, versions[id]!), pictures)).hash;
          }
          failedInRow = 0;
        } on DrimeException {
          failed++;
          failedInRow++;
        } on IOException {
          failed++;
          failedInRow++;
        }
      }
    }
    final written = await write(print);
    await _trash([for (final id in plan.stale) there[id]!]);
    return (print: written, isComplete: failed == 0);
  }

  Future<String> _write(
    AgentCatalog catalog, {
    required int generation,
    required DateTime now,
    required String app,
    required String? last,
    required Map<String, String> pictures,
    required Map<String, DrimeEntry> known,
  }) async {
    final used = <int>{};
    Future<Map<String, Object?>> store(AgentDraft draft) async {
      final name = '${draft.name}.json.deflate';
      final entry = known[name] ??= await _upload(_pack(draft.json), name, folder);
      used.add(entry.id);
      return {'name': name, 'hash': entry.hash, 'bytes': entry.size};
    }

    final index = catalog.index(generation: generation, now: now, app: app);
    for (final slice in catalog.slices) {
      (index['shards']! as List).add({
        'key': slice.key,
        'from': AgentText.time(slice.rows.first.taken, slice.rows.first.offset),
        'to': AgentText.time(slice.rows.last.taken, slice.rows.last.offset),
        'count': slice.rows.length,
        for (final MapEntry(key: kind, value: draft) in catalog.shard(slice, pictures).entries)
          kind: await store(draft),
      });
    }
    if (catalog.duplicateDraft() case final draft?) {
      index['duplicates'] = await store(draft);
    }
    final people = {for (final person in (index['people']! as List).cast<Map<String, Object?>>()) person['id']: person};
    final fits = <Object?>[];
    for (final part in catalog.fitDrafts()) {
      fits.add({'key': part.key, 'file': await store(part.draft)});
      for (final id in part.people) {
        people[id]?['fit'] = part.key;
      }
    }
    if (fits.isNotEmpty) {
      index['fits'] = fits;
    }
    final print = AgentCatalog.fingerprint(index);
    final current = _newest(known.values, AgentFormat.index);
    if (current == null || print != last) {
      const name = '${AgentFormat.index}.json.deflate';
      used.add((await _upload(_pack(utf8.encode(jsonEncode(index))), name, folder)).id);
    } else {
      used.add(current.id);
    }
    // a fresh listing of this folder: nothing else can be among them
    final present = (await api.children(folder)).where((entry) => !entry.isFolder).toList();
    if (_newest(present, AgentFormat.results) case final results?) {
      used.add(results.id);
    }
    final stale = present.where((entry) => !used.contains(entry.id) && AgentFiles.isOurs(entry.name)).toList();
    await _discard(stale);
    known.removeWhere((_, entry) => stale.any((old) => old.id == entry.id));
    for (final entry in present.where((entry) => used.contains(entry.id))) {
      known[entry.name] = entry;
    }
    return print;
  }
}
