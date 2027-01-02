import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/agents/agent_catalog.dart';
import 'package:immich_mobile/drime/agents/agent_drive.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_details.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_server.dart';
import 'package:immich_mobile/drime/drime_sharing.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/drime/shared_notes.dart';

// The logs are public: only counts and yes or no.

class _Store implements DrimeTokenStore {
  DrimeTokens? tokens;

  @override
  Future<DrimeTokens?> read() async => tokens;

  @override
  Future<void> write(DrimeTokens? tokens) async => this.tokens = tokens;
}

var _failures = 0;

void check(String what, bool ok, [String detail = '']) {
  stdout.writeln(
    'CHECK $what: ${ok ? 'ok' : 'FAILED'}${detail.isEmpty ? '' : ' ($detail)'}',
  );
  if (!ok) {
    _failures++;
  }
}

String _plain(Object error) => error is DrimeException
    ? 'Drime status ${error.status}'
    : 'error of type ${error.runtimeType}';

final _random = Random.secure();

/// A real picture with content of its own every time, so that Drime makes a small one of it
Uint8List picture(int side) {
  Uint8List chunk(String type, List<int> data) {
    final body = [...ascii.encode(type), ...data];
    var crc = 0xffffffff;
    for (final byte in body) {
      crc ^= byte;
      for (var bit = 0; bit < 8; bit++) {
        crc = crc.isOdd ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
      }
    }
    final head = ByteData(4)..setUint32(0, data.length);
    final tail = ByteData(4)..setUint32(0, crc ^ 0xffffffff);
    return Uint8List.fromList([
      ...head.buffer.asUint8List(),
      ...body,
      ...tail.buffer.asUint8List(),
    ]);
  }

  final size = ByteData(13)
    ..setUint32(0, side)
    ..setUint32(4, side)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  final lines = BytesBuilder();
  for (var y = 0; y < side; y++) {
    lines.addByte(0);
    lines.add(List.generate(side * 3, (_) => _random.nextInt(256)));
  }
  return Uint8List.fromList([
    ...const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    ...chunk('IHDR', size.buffer.asUint8List()),
    ...chunk('IDAT', zlib.encode(lines.takeBytes())),
    ...chunk('IEND', const []),
  ]);
}

/// The list for AI assistants, in the test folder instead of the app's own
Future<void> _assistants(
  DrimeApi api,
  DrimeEntry top,
  Directory directory,
) async {
  final assistants = AgentDrive(
    api,
    await api.folder('Assistants', top),
    directory,
  );
  await assistants.prepare();
  AgentCatalog catalog(int count) => AgentCatalog(
    sharing: const AgentSharing(changes: true),
    rows: [
      for (var i = 0; i < count; i++)
        AgentRow(
          id: 'p$i',
          isVideo: false,
          taken: DateTime.utc(2026, 1, 1 + i),
          offset: Duration.zero,
          name: 'photo $i',
          size: 1,
          original: (hash: 'h', name: 'photo', bytes: 1, mime: 'image/jpeg'),
        ),
    ],
  );
  Future<String> export(int count, String? last) async => (await assistants.export(
    catalog(count),
    generation: count,
    now: DateTime.now(),
    app: 'check',
    last: last,
    picture: null,
    // no other phone takes the turn during the check
    holds: () async => true,
  )).print;
  Future<List<DrimeEntry>> lists() async => [
    for (final entry in await api.children(assistants.folder))
      if (!entry.isFolder) entry,
  ];
  final print = await export(2, null);
  final first = await lists();
  final index = first
      .where((entry) => entry.name.startsWith('agent-index'))
      .single;
  final read = await (await api.download(index.hash))
      .expand((bytes) => bytes)
      .toList();
  final json = jsonDecode(utf8.decode(ZLibCodec(raw: true).decode(read)));
  check(
    'the list for assistants is written and can be read',
    first.length == 2 && json['totals']['items'] == 2,
  );
  await export(2, print);
  final same = await lists();
  check(
    'the same list is not written again',
    {for (final entry in same) entry.id}
        .containsAll([for (final entry in first) entry.id]),
  );
  await export(1, print);
  final next = await lists();
  check(
    'a new list replaces the old one',
    next.length == 2 &&
        next.every((entry) => first.every((old) => old.id != entry.id)),
    '${next.length}',
  );
  await assistants.writeResults(const {'changes': <Object>[]});
  await assistants.clear();
  check('and it can be taken away', (await lists()).isEmpty);
}

/// Sends a picture of its own into a [folder] that this run made.
Future<DrimeEntry> _send(
  DrimeApi api,
  DrimeEntry folder,
  String name,
  Directory directory,
) async {
  final file = File('${directory.path}/${DrimeOAuth.random(6)}')
    ..writeAsBytesSync(picture(20));
  return api.upload((
    file: file,
    name: name,
    size: file.lengthSync(),
    mime: 'image/png',
    parentId: folder.id,
    sha256: sha256.convert(file.readAsBytesSync()).toString(),
    lastModified: DateTime.utc(2024, 5, 4),
  ));
}

/// What Drime does with a name that is taken, in folders made here. What it answers is only noted: the app relies on
/// neither.
Future<void> _taken(
  DrimeApi api,
  DrimeLibrary library,
  DrimeEntry top,
  Directory directory,
) async {
  final folder = await api.createFolder('Names', top);
  final elsewhere = await api.createFolder('Names elsewhere', top);
  Future<bool> isThere(DrimeEntry file) async =>
      (await api.children(folder)).any((entry) => entry.id == file.id);

  final first = await _send(api, folder, 'same.png', directory);
  await _send(api, folder, 'same.png', directory);
  final trash = await api.trashed();
  check(
    'noted: a second file of one name is sent',
    true,
    'the first is ${await isThere(first) ? 'still there' : 'gone'}, ${trash.containsKey(first.id) ? '' : 'not '}in the trash',
  );

  final before = await _send(api, folder, 'copied.png', directory);
  final other = await _send(api, elsewhere, 'copied.png', directory);
  final copies = await api.duplicate([other.id], folder.id);
  final copy = await api.entry(copies.single.id);
  check(
    'noted: a copy whose name is taken is made',
    true,
    'the one before is ${await isThere(before) ? 'still there' : 'gone'}, the copy is called ${copy.name == 'copied.png' ? 'the same' : 'something else'}',
  );

  final lone = await _send(api, folder, 'lone.png', directory);
  await api.rename(lone.id, 'renamed.png');
  check(
    'a file gets another name and stays the same file',
    await isThere(lone) && (await api.entry(lone.id)).name == 'renamed.png',
  );
}

/// Whether Drime says of a file that the folder it lies in was trashed. The app does not rely on it.
Future<void> _trashedFolder(
  DrimeApi api,
  DrimeLibrary library,
  DrimeEntry top,
  Directory directory,
) async {
  final month = await api.createFolder('Month', top);
  final inner = await api.createFolder('Day', month);
  final file = await _send(api, inner, 'inside.png', directory);
  final hashes = {file.id: (await api.entry(file.id)).fileHash ?? ''};
  check(
    'Drime names the folder a file lies in, up to the top',
    (await api.entry(file.id)).parentId == inner.id &&
        (await api.entry(inner.id)).parentId == month.id &&
        (await api.entry(month.id)).parentId == top.id &&
        (await api.entry(top.id)).parentId == null,
  );
  check(
    'a file in its folder is held',
    (await library.stillHolds(hashes)).contains(file.id),
  );
  await api.trash([month.id]);
  final trash = await api.trashed();
  Future<String> says(DrimeEntry entry) async {
    try {
      return (await api.entry(entry.id)).deletedAt == null ? 'no' : 'yes';
    } on DrimeException catch (error) {
      return 'status ${error.status}';
    }
  }

  check(
    'noted: a folder is trashed with a file in a folder in it',
    true,
    'in the trash: folder ${trash.containsKey(month.id)}, folder in it ${trash.containsKey(inner.id)}, file ${trash.containsKey(file.id)}; '
        'says it is deleted: folder ${await says(month)}, folder in it ${await says(inner)}, file ${await says(file)}',
  );
  check(
    'a file in a trashed folder is not held any more',
    (await library.stillHolds(hashes)).isEmpty,
  );
}

Future<void> main() async {
  final token = Platform.environment['DRIME_TOKEN'] ?? '';
  if (token.isEmpty) {
    stdout.writeln('CHECK key: FAILED (no Drime key for this run)');
    exit(1);
  }
  final directory = await Directory.systemTemp.createTemp('fotos');
  final store = _Store()..tokens = DrimeTokens.personal(token);
  final api = DrimeApi(store);
  final root = 'Fotos Android check ${DrimeOAuth.random(6)}';
  final library = DrimeLibrary(
    api,
    device: 'Check phone',
    directory: directory,
    root: root,
  );
  await library.load();
  final server = DrimeServer(
    api: api,
    library: library,
    secret: 'secret',
    directory: directory,
  );
  final client = HttpClient();

  Future<HttpClientResponse> call(
    String method,
    String path, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}/api$path'),
    );
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer secret');
    headers.forEach(request.headers.set);
    if (body != null) {
      request.write(jsonEncode(body));
    }
    return request.close();
  }

  Future<List<Map<String, dynamic>>> lines(
    String method,
    String path,
    Object body,
  ) async {
    final response = await call(method, path, body: body);
    return [
      for (final line in const LineSplitter().convert(
        await utf8.decodeStream(response),
      ))
        jsonDecode(line) as Map<String, dynamic>,
    ];
  }

  Future<List<Map<String, dynamic>>> sync() async {
    final events = await lines('POST', '/sync/stream', {
      'types': ['AuthUsersV1', 'AssetsV2', 'AssetExifsV1'],
    });
    final last = events.last;
    await (await call(
      'POST',
      '/sync/ack',
      body: {
        'acks': [last['ack']],
      },
    )).drain<void>();
    return last['type'] == 'SyncResetV1' ? sync() : events;
  }

  Future<Map<String, dynamic>> backUp(
    File file,
    String name, {
    String? album,
  }) async => (await lines('POST', '/drime/backup', {
    'path': file.path,
    'name': name,
    'album': album,
    'taken': DateTime.utc(2024, 5, 4, 3, 2, 1).millisecondsSinceEpoch,
    'latitude': 48.0,
    'longitude': 11.0,
    'checksum': base64Encode(sha256.convert(await file.readAsBytes()).bytes),
    'job': name,
  })).last;

  int entryId(Object? asset) => int.parse('$asset'.substring(24), radix: 16);

  try {
    await server.start(0);
    final me = await call('GET', '/users/me');
    check('the account is read', me.statusCode == 200);
    await me.drain<void>();
    final storage = jsonDecode(
      await utf8.decodeStream(await call('GET', '/server/storage')),
    ) as Map;
    check('the storage is read', (storage['diskSizeRaw'] as num) > 0);

    // the listing of the real library, only counted
    final watch = Stopwatch()..start();
    final real = DrimeLibrary(
      api,
      device: 'Check phone',
      directory: Directory('${directory.path}/real')..createSync(),
    );
    await real.load();
    await real.refresh();
    final items = real.items;
    check(
      'the library is listed',
      true,
      '${items.length} items, ${items.where((i) => i.isTrashed).length} of them in the trash, ${items.where((i) => i.isHidden).length} hidden, ${items.where((i) => i.isVideo).length} videos, '
          '${items.where((i) => i.motionId != null).length} with motion, '
          '${items.where((i) => i.entry.fileHash == null).length} without a hash, '
          '${items.where((i) => i.entry.thumbnail == null).length} without a small picture, '
          '${items.where((i) => i.entry.capturedAt == null).length} without a capture time, ${watch.elapsed.inSeconds} s',
    );
    // what the files say about themselves: of some of the newest, only counted
    final read = DrimeDetailsStore(
      api,
      real,
      directory: Directory('${directory.path}/real'),
      isFree: () async => true,
    );
    final open = items.where((i) => !i.isTrashed && !i.isHidden).toList()
      ..sort((a, b) => b.taken.compareTo(a.taken));
    for (final (kind, some) in [
      ('photos', open.where((i) => !i.isVideo).take(40).toList()),
      ('videos', open.where((i) => i.isVideo).take(20).toList()),
    ]) {
      watch.reset();
      for (final item in some) {
        await read.read(item.entry);
      }
      final found = [for (final item in some) read.of(item.entry)!];
      final sized = found
          .where((d) => (d.width ?? 0) > 0 && (d.height ?? 0) > 0)
          .length;
      check(
        'the details of $kind are read',
        some.isEmpty || sized * 10 >= some.length * 8,
        '${some.length} read, $sized with a size, ${found.where((d) => d.make != null).length} with a camera, '
            '${found.where((d) => d.latitude != null).length} with a place, '
            '${found.where((d) => d.duration != null).length} with a length, ${watch.elapsed.inSeconds} s',
      );
    }
    await read.close();
    await real.close();

    check(
      'an empty library syncs',
      (await sync()).where((e) => e['type'] == 'AssetV2').isEmpty,
    );

    final small = File('${directory.path}/small')
      ..writeAsBytesSync(picture(200));
    final large = File('${directory.path}/large')
      ..writeAsBytesSync(picture(1800));
    final first = await backUp(small, 'one.png');
    check(
      'a small picture is backed up',
      first['id'] != null,
      'status ${first['status'] ?? 'none'}',
    );
    final second = await backUp(large, 'two.png', album: 'Holiday');
    check(
      'a large picture is backed up in parts',
      second['id'] != null,
      '${large.lengthSync() >> 20} MB',
    );
    final again = await backUp(small, 'other name.png', album: 'Holiday');
    check('the same content is not sent twice', again['id'] == first['id']);

    for (final (what, file, reply) in [
      ('small', small, first),
      ('large', large, second),
    ]) {
      final hash = sha256.convert(file.readAsBytesSync()).toString();
      check(
        'Drime confirms the $what file',
        await api.verify(entryId(reply['id']), hash),
      );
      final wrong = await api
          .verify(entryId(reply['id']), 'a' * 64)
          .then((ok) => ok, onError: (_) => false);
      check('Drime does not confirm a wrong hash for the $what file', !wrong);
      final original = await call('GET', '/assets/${reply['id']}/original');
      final bytes = await original.fold(
        BytesBuilder(copy: false),
        (all, part) => all..add(part),
      );
      check(
        'the $what file comes back whole',
        sha256.convert(bytes.takeBytes()).toString() == hash,
      );
    }

    final part = await call(
      'GET',
      '/assets/${second['id']}/original',
      headers: {'range': 'bytes=100-199'},
    );
    final got = await part.fold(
      BytesBuilder(copy: false),
      (all, bytes) => all..add(bytes),
    );
    final wanted = large.readAsBytesSync().sublist(100, 200);
    check(
      'a part of a file comes back',
      part.statusCode == 206 &&
          base64Encode(got.takeBytes()) == base64Encode(wanted),
    );

    final events = await sync();
    // the account's trash comes along
    final assets = events
        .where((e) => e['type'] == 'AssetV2')
        .map((e) => e['data'] as Map)
        .where((asset) => asset['deletedAt'] == null)
        // not those of albums the account shares
        .where(
          (asset) =>
              '${asset['ownerId']}'.startsWith('00000000-0000-4000-8001-'),
        )
        .toList();
    check('both arrive in the app', assets.length == 2, '${assets.length}');
    check(
      'with the time they were taken',
      assets.every(
        (a) => '${a['fileCreatedAt']}'.startsWith('2024-05-04T03:02:01'),
      ),
    );
    check(
      'nothing new syncs nothing',
      (await sync()).where((e) => e['type'] == 'AssetV2').isEmpty,
    );

    await library.refresh(force: true);
    check(
      'a new listing finds the same',
      library.items.where((item) => !item.isTrashed).length == 2,
    );
    check(
      'and changes nothing in the app',
      (await sync()).where((e) => '${e['type']}'.startsWith('Asset')).isEmpty,
    );
    check(
      'Drime keeps the hashes',
      library.items.every((i) => i.entry.fileHash != null),
    );

    var status = 0;
    for (var attempt = 0; attempt < 6 && status != 200; attempt++) {
      await Future<void>.delayed(const Duration(seconds: 3));
      final thumbnail = await call(
        'GET',
        '/assets/${second['id']}/thumbnail?size=thumbnail',
      );
      status = thumbnail.statusCode;
      await thumbnail.drain<void>();
    }
    check('a small picture is served', status == 200, 'status $status');
    // what the person changes: into the lists in Drime, and back as another phone reads them
    final (one, two) = (first['id'], second['id']);
    Future<int> change(String method, String path, [Object? body]) async {
      final response = await call(method, path, body: body);
      await response.drain<void>();
      return response.statusCode;
    }

    await change('PATCH', '/assets', {
      'ids': [one],
      'isFavorite': true,
      'description': 'Check',
    });
    await change('PATCH', '/assets', {
      'ids': [two],
      'visibility': 'locked',
    });
    await library.share();
    final other = DrimeLibrary(
      api,
      device: 'Other phone',
      directory: Directory('${directory.path}/other')..createSync(),
      root: root,
    );
    await other.load();
    await other.refresh();
    check(
      'another device sees this one and its folder, and claims nothing',
      other.devices.others.length == 1 &&
          other.devices.others.single.hasFolder &&
          !other.devices.isClaimed,
    );
    DrimeItem? there(Object? id) => other.item(entryId(id));
    check(
      'a hidden photo is hidden on another phone',
      there(two)?.isHidden == true && there(one)?.isHidden == false,
    );
    check('a favourite and its caption arrive there', switch (there(one)) {
      final item? =>
        other.notes.photo(item.entry, 'favorite') == true &&
            other.notes.photo(item.entry, 'description') == 'Check',
      null => false,
    });
    String? unsent;
    library.unsent = (error) => unsent = _plain(error);
    check('a second change replaces the lists', await () async {
      await change('PATCH', '/assets', {
        'ids': [one],
        'isFavorite': false,
      });
      await library.share();
      if (unsent != null) {
        // Drime was too busy: the app sends it again later, as here
        stdout.writeln('sent again after: $unsent');
        await library.share();
      }
      final top = await api.findFolder(root, null);
      final names = [
        for (final entry in await api.children(top))
          if (!entry.isFolder) entry.name,
      ];
      // the hidden photos, the notes and the devices, one file each
      return names.where((name) => name.endsWith('.json')).length == 3;
    }());

    check(
      'a photo goes to the trash',
      await change('DELETE', '/assets', {
            'ids': [one],
          }) ==
          204,
    );
    await other.refresh(force: true);
    check('and is there for another phone', there(one)?.isTrashed == true);
    check(
      'it comes back',
      await change('POST', '/trash/restore/assets', {
            'ids': [one],
          }) ==
          200,
    );
    await other.refresh(force: true);
    check(
      'into its folder',
      there(one)?.isTrashed == false && there(one)?.folder == 'Check phone',
    );
    check('what is not in the trash is not deleted for good', await () async {
      try {
        await api.erase([library.entry(entryId(one))!]);
        return false;
      } on DrimeException catch (error) {
        return error.status == 409;
      }
    }());
    await other.close();

    // An album to share, in the folder of this check. Nobody is invited: Drime would send mail.
    final account = await api.me();
    final top = await api.findFolder(root, null);
    SharedAlbums albums(String name) => SharedAlbums(
      api,
      library,
      directory: Directory('${directory.path}/$name')..createSync(),
      home: top,
    );
    final shared = albums('shared');
    await shared.load(account);
    final album = await shared.create('Check album');
    final sources = [
      for (final id in [one, two])
        (
          main: library.entry(entryId(id))!,
          motion: null,
          edited: null,
          taken: DateTime.utc(2024, 5, 4, 3, 2, 1),
          offset: const Duration(hours: 2),
          ratio: 1.5,
          duration: null,
        ),
    ];
    final added = await shared.add(album.folder, sources);
    check(
      'Drime copies photos into a shared album',
      added.done == 2 && added.failed == 0,
      '${added.done} of 2',
    );
    final elsewhere = albums('shared-elsewhere');
    await elsewhere.load(account);
    await elsewhere.refresh();
    final seen = elsewhere.album(album.folder);
    check(
      'another phone finds the album with both',
      seen?.photos.length == 2 && seen!.isMine,
    );
    check(
      'with the times from the notes',
      seen?.photos.every(
            (photo) =>
                photo.taken == DateTime.utc(2024, 5, 4, 3, 2, 1) &&
                photo.offset == const Duration(hours: 2),
          ) ??
          false,
    );
    check(
      'the copies are not the originals',
      seen?.photos.every((p) => library.entry(p.entry.id) == null) ?? false,
    );
    var link = await shared.setLink(
      album.folder,
      password: 'check',
      download: false,
    );
    check('a link is made', link.url != null);
    final address = link.hash;
    link = await shared.setLink(album.folder, download: true);
    check(
      'and changed without a new address',
      link.hash == address && (await shared.readLink(album.folder)) != null,
    );
    await shared.removeLink(album.folder);
    check('and turned off', await shared.readLink(album.folder) == null);
    await shared.rename(album.folder, 'Check album 2');
    final gone = await shared.remove(album.folder, [
      shared.album(album.folder)!.photos.first.entry.id,
    ]);
    final left = await api.children(shared.album(album.folder)!.entry);
    check(
      'one is taken out, the originals stay',
      gone.length == 1 &&
          left.where((entry) => !SharedNotes.isFile(entry.name)).length == 1 &&
          !await library.isTrashed(entryId(one)) &&
          !await library.isTrashed(entryId(two)),
    );
    await shared.delete(album.folder);
    check(
      'the album goes to the trash',
      await library.isTrashed(entryId(two)) == false && shared.albums.isEmpty,
    );

    await _taken(api, library, top!, directory);
    await _trashedFolder(api, library, top, directory);
    await _assistants(api, await api.folder(root, null), directory);
    final withMe = await api.foldersSharedWithMe();
    check('folders of others are listed', true, '${withMe.length}');
  } catch (error) {
    check('the run', false, _plain(error));
  } finally {
    try {
      final folder = await api.findFolder(root, null);
      if (folder != null) {
        await api.json(
          'POST',
          'file-entries/delete',
          body: {
            'entryIds': [folder.id],
            'deleteForever': false,
          },
        );
      }
      check(
        'the test folder is in the trash',
        await api.findFolder(root, null) == null,
      );
    } catch (error) {
      check('the test folder is in the trash', false, _plain(error));
    }
    await server.stop();
    client.close(force: true);
    await directory.delete(recursive: true);
  }
  exit(_failures == 0 ? 0 : 1);
}
