import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/restore_originals.dart';

class _Place implements RestorePlace {
  final files = <String, List<int>>{};
  final items = <RestoreItem>[];
  final phone = <String, List<int>>{};

  /// Photos of the phone the app has not read yet: name → ID
  final notRead = <String, String>{};
  final downloads = <String>[];
  final dropped = <String>[];
  final damaged = <String>{};

  /// Android hands out something else than it was given
  var isSpoiling = false;
  var isUnreadable = false;
  var free = 100 * RestoreRules.gigabyte;
  var isWifi = true;
  var isOnline = true;
  Completer<void>? hold;

  String add(String name, List<int> data, {String device = 'Galaxy S25', int day = 1, bool isHashed = true}) {
    final id = 'item-${items.length}';
    files[id] = data;
    items.add((
      id: id,
      name: name,
      device: device,
      size: data.length,
      taken: DateTime(2026, 1, day),
      sha256: isHashed ? '${sha256.convert(data)}' : null,
    ));
    return id;
  }

  static String _hash(List<int> data) => base64Encode(sha256.convert(data).bytes);

  @override
  Future<({String own, Map<String, String> names, int hidden, List<RestoreItem> items})> inDrime() async {
    if (!isOnline) {
      throw const SocketException('gone');
    }
    return (names: const <String, String>{}, own: 'Galaxy S25', hidden: 2, items: items);
  }

  @override
  Future<Set<String>> onPhone() async => {
    for (final MapEntry(:key, :value) in phone.entries)
      if (!notRead.containsValue(key)) _hash(value),
  };

  @override
  Future<List<String>> unread(String name) async => [?notRead[name]];

  @override
  Future<String?> hash(String localId) async => phone[localId] == null || isUnreadable ? null : _hash(phone[localId]!);

  @override
  Future<void> download(String id, File file) async {
    downloads.add(id);
    await hold?.future;
    if (!isOnline) {
      throw const SocketException('gone');
    }
    await file.writeAsBytes(damaged.contains(id) ? [...files[id]!.skip(1), 0] : files[id]!);
  }

  @override
  Future<String?> save(File file, String name, DateTime taken) async {
    final id = '${Random().nextInt(1 << 30)}';
    phone[id] = [...await file.readAsBytes(), if (isSpoiling) 0];
    return id;
  }

  @override
  Future<void> dropSmallCopy(String id) async => dropped.add(items.singleWhere((item) => item.id == id).name);
  @override
  Future<bool> has(String localId) async => phone.containsKey(localId);
  @override
  Future<int> freeSpace() async => free;
  @override
  Future<bool> isCharging() async => false;
  @override
  Future<bool> isUnmetered() async => isWifi;
  @override
  Future<bool> isReachable() async => isOnline;
  @override
  Future<bool> mayRead() async => true;
}

void main() {
  late Directory directory;
  late _Place place;
  late RestoreOriginals restore;

  RestoreOriginals open() => RestoreOriginals(
    place,
    file: File('${directory.path}/restore.json'),
    parts: Directory('${directory.path}/parts'),
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('restore');
    place = _Place();
    restore = open();
  });

  tearDown(() async {
    await restore.stop();
    await directory.delete(recursive: true);
  });

  test('brings back what is missing, newest first, each content once', () async {
    place.phone['here'] = [1];
    place.add('a.jpg', [1], day: 9);
    final old = place.add('b.jpg', [2], day: 2);
    final recent = place.add('c.jpg', [3], day: 5);
    place.add('c copy.jpg', [3], day: 3);
    place.add('other.jpg', [4], device: 'iPhone', day: 8);

    final overview = await restore.overview();
    expect(overview.hidden, 2);
    expect(overview.devices, {'Galaxy S25': (count: 2, bytes: 2), 'iPhone': (count: 1, bytes: 1)});

    await restore.start({'Galaxy S25'});
    expect(place.downloads, [recent, old]);
    expect(
      place.phone.values,
      containsAll([
        [3],
        [2],
      ]),
    );
    // (two at a time: which one is done first is open)
    expect(place.dropped, unorderedEquals(['c.jpg', 'b.jpg']));
    expect((restore.state.isActive, restore.state.done, restore.failed), (false, 2, 0));
    expect(Directory('${directory.path}/parts').listSync(), isEmpty);
  });

  test('what came back is not counted as missing before the app has read it', () async {
    final id = place.add('a.jpg', [1]);
    place.add('other.jpg', [2], device: 'iPhone');
    await restore.start({'Galaxy S25'});
    place.notRead['a.jpg'] = restore.state.saved[id]!;
    expect((await restore.overview()).devices, {'Galaxy S25': (count: 0, bytes: 0), 'iPhone': (count: 1, bytes: 1)});
    // unless the person removed it since
    place.phone.clear();
    expect((await restore.overview()).devices['Galaxy S25'], (count: 1, bytes: 1));
  });

  test('a damaged file does not come onto the phone', () async {
    place.damaged.add(place.add('a.jpg', [1, 2, 3]));
    await restore.start({'Galaxy S25'});
    expect(place.phone, isEmpty);
    expect((restore.state.done, restore.failed), (0, 1));
    expect(place.dropped, isEmpty);
  });

  test('what Android did not keep as it was comes again', () async {
    place
      ..add('a.jpg', [1, 2])
      ..add('unknown.jpg', [3, 4], isHashed: false)
      ..isSpoiling = true;
    await restore.start({'Galaxy S25'});
    expect((restore.state.done, restore.failed), (0, 2));
    expect(place.dropped, isEmpty);

    await restore.stop();
    restore = open();
    place.isSpoiling = false;
    await restore.start({'Galaxy S25'});
    expect((restore.state.done, restore.failed), (2, 0));
    expect(
      place.phone.values,
      containsAll([
        [1, 2],
        [3, 4],
      ]),
    );
    expect(place.dropped, unorderedEquals(['a.jpg', 'unknown.jpg']));
  });

  test('what could not be read at once is looked at again and does not come twice', () async {
    place
      ..add('a.jpg', [1, 2])
      ..add('unknown.jpg', [3, 4], isHashed: false)
      ..isUnreadable = true;
    await restore.start({'Galaxy S25'});
    expect((restore.state.done, restore.failed), (0, 2));

    place.isUnreadable = false;
    await restore.start({'Galaxy S25'});
    // (the app knows the bytes of the first by now)
    expect((restore.state.done, restore.failed, place.phone.length), (1, 0, 2));
  });

  test('nothing comes twice, also when the app has not read it yet', () async {
    place.phone['there'] = [1];
    place.notRead['a.jpg'] = 'there';
    place.add('a.jpg', [1]);
    place.add('unknown.jpg', [2], isHashed: false);
    await restore.start({'Galaxy S25'});
    expect(place.phone, hasLength(2));
    // the one Drime knows no hash of was brought back before: it does not come again
    restore = open();
    await restore.start({'Galaxy S25'});
    expect(place.phone, hasLength(2));
    // unless the person removed it since
    place.phone.removeWhere((id, _) => id != 'there');
    await restore.start({'Galaxy S25'});
    expect(place.phone, hasLength(2));
  });

  test('leaves the space free that is to stay free', () async {
    place.add('a.jpg', [1]);
    place.free = 10 * RestoreRules.gigabyte + 1;
    await restore.start({'Galaxy S25'});
    expect((restore.tooLarge, place.phone.length, restore.state.isActive), (1, 0, true));
    place.free = 10 * RestoreRules.gigabyte + 2;
    await restore.kick();
    expect((restore.tooLarge, place.phone.length, restore.state.isActive), (0, 1, false));
  });

  test('waits for Wi-Fi and for Drime, and goes on after the app was closed', () async {
    place
      ..add('a.jpg', [1])
      ..isWifi = false;
    await restore.start({'Galaxy S25'});
    expect(restore.waitsFor, RestoreWait.wifi);
    expect(place.downloads, isEmpty);
    await restore.stop();

    restore = open();
    place
      ..isWifi = true
      ..isOnline = false;
    await restore.kick();
    expect(restore.waitsFor, RestoreWait.connection);
    place.isOnline = true;
    await restore.kick();
    expect((restore.state.done, restore.state.isActive), (1, false));
  });

  test('a pause ends after what is on its way', () async {
    for (var i = 0; i < 10; i++) {
      place.add('$i.jpg', [i]);
    }
    place.hold = Completer();
    unawaited(restore.start({'Galaxy S25'}));
    while (place.downloads.length < 3) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final paused = restore.pause();
    place.hold!.complete();
    await paused;
    expect((place.phone.length, restore.state.isActive, restore.state.isPaused), (3, true, true));
    await restore.kick();
    expect(place.phone, hasLength(3));
    await restore.resume();
    expect((place.phone.length, restore.state.isActive), (10, false));
  });
}
