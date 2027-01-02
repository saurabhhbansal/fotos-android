import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/app_hold.service.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/domain/services/restore_notice.service.dart';
import 'package:immich_mobile/drime/restore_originals.dart';
import 'package:mocktail/mocktail.dart';

class _Worker extends Mock implements BackgroundWorkerFgService {}

class _Place implements RestorePlace {
  final files = <String, List<int>>{};
  final items = <RestoreItem>[];
  final phone = <String, List<int>>{};

  /// Photos of the phone the app has not read yet: name → ID
  final notRead = <String, String>{};
  final downloads = <String>[];
  final dropped = <String>[];
  final damaged = <String>{};
  final taken = <String>{};

  /// Checksums of what came back, by name
  final back = <String, String>{};

  /// Downloads that break off half-way, once
  final breaking = <String>{};
  final resumed = <String>[];

  /// Android hands out something else than it was given
  var isSpoiling = false;
  var isUnreadable = false;
  var free = 100 * RestoreRules.gigabyte;
  var isWifi = true;
  var isOnline = true;
  Completer<void>? hold;

  String add(
    String name,
    List<int> data, {
    String device = 'Galaxy S25',
    int day = 1,
    bool isHashed = true,
    String? album,
    List<int>? motion,
  }) {
    final id = 'item-${items.length}';
    files[id] = data;
    items.add((
      id: id,
      name: name,
      device: device,
      size: data.length,
      taken: DateTime(2026, 1, day),
      sha256: isHashed ? '${sha256.convert(data)}' : null,
      isEdited: false,
      album: album,
      motion: motion == null
          ? null
          : (id: '$id-motion', name: '$name.mov', size: motion.length, sha256: '${sha256.convert(motion)}'),
    ));
    if (motion != null) {
      files['$id-motion'] = motion;
    }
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
  Future<Set<String>> originalsTaken() async => taken;

  @override
  Future<void> download(String id, File file, {required bool resume}) async {
    downloads.add(id);
    await hold?.future;
    if (!isOnline) {
      throw const SocketException('gone');
    }
    final data = damaged.contains(id) ? [...files[id]!.skip(1), 0] : files[id]!;
    if (breaking.remove(id)) {
      await file.writeAsBytes(data.sublist(0, data.length ~/ 2));
      // (the connection is what broke)
      isOnline = false;
      throw const SocketException('gone');
    }
    final before = resume && file.existsSync() ? file.lengthSync() : 0;
    if (before > 0) {
      resumed.add(id);
    }
    await file.writeAsBytes(data.sublist(before), mode: before > 0 ? FileMode.append : FileMode.write);
  }

  @override
  Future<String?> save(File file, RestoreItem item) async {
    final id = '${Random().nextInt(1 << 30)}';
    phone[id] = [...await file.readAsBytes(), if (isSpoiling) 0];
    return id;
  }

  @override
  Future<void> cameBack(RestoreItem item, String localId, String checksum) async {
    dropped.add(item.name);
    back[item.name] = checksum;
  }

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

  test('a Live Photo comes back with its video, and counts once', () async {
    place.add('IMG_1.heic', [1, 2], motion: [3, 4, 5]);
    expect((await restore.overview()).devices, {'Galaxy S25': (count: 1, bytes: 5)});
    await restore.start({'Galaxy S25'});
    expect(
      place.phone.values,
      unorderedEquals([
        [1, 2],
        [3, 4, 5],
      ]),
    );
    expect((restore.state.done, restore.state.doneBytes, restore.failed), (1, 5, 0));
  });

  test('a Live Photo whose video does not come is not brought at all, and comes whole the next time', () async {
    final id = place.add('IMG_1.heic', [1, 2], motion: [3, 4, 5]);
    place.damaged.add('$id-motion');
    await restore.start({'Galaxy S25'});
    expect(place.phone, isEmpty);
    expect((restore.state.done, restore.failed), (0, 1));
    place.damaged.clear();
    await restore.retry();
    expect(place.phone, hasLength(2));
  });

  test('a video that is on the phone already does not come twice', () async {
    place.phone['here'] = [3];
    final id = place.add('IMG_1.heic', [1], motion: [3]);
    expect(await restore.bring({id}), (saved: 1, failed: 0, isShort: false));
    expect(
      place.phone.values,
      unorderedEquals([
        [3],
        [1],
      ]),
    );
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

  test('keeps the app going while it runs or waits, with a button in the notification that pauses', () async {
    final phone = _Worker();
    when(
      () => phone.restoreBegan(
        title: any(named: 'title'),
        stopLabel: any(named: 'stopLabel'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => phone.backupProgress(
        any(),
        done: any(named: 'done'),
        total: any(named: 'total'),
      ),
    ).thenAnswer((_) async {});
    when(phone.backupEnded).thenAnswer((_) async {});
    final hold = AppHold(phone);
    final notice = RestoreNotice(hold);
    restore.changed = () => notice.follow(restore);
    place
      ..add('a.jpg', [1])
      ..isWifi = false;

    await restore.start({'Galaxy S25'});
    await pumpEventQueue();
    expect(restore.goesOn, isTrue);
    verify(
      () => phone.restoreBegan(
        title: any(named: 'title'),
        stopLabel: any(named: 'stopLabel'),
      ),
    ).called(1);
    verifyNever(phone.backupEnded);

    hold.onStop();
    await pumpEventQueue();
    expect((restore.state.isPaused, restore.goesOn), (true, false));
    verify(phone.backupEnded).called(1);

    place.isWifi = true;
    await restore.resume();
    await pumpEventQueue();
    expect((restore.state.isActive, restore.goesOn), (false, false));
    verify(phone.backupEnded).called(1);
  });

  test('what this app took off the phone comes back without choosing a folder, and only that', () async {
    place.taken.add(place.add('freed.jpg', [1]));
    place.add('deleted by hand.jpg', [2]);
    place.add('other.jpg', [3], device: 'iPhone');

    final overview = await restore.overview();
    expect(overview.freed, (count: 1, bytes: 1));
    expect(overview.knowsFreed, isTrue);
    expect(overview.devices, {'Galaxy S25': (count: 1, bytes: 1), 'iPhone': (count: 1, bytes: 1)});

    await restore.start({}, withFreed: false);
    expect(place.phone, isEmpty);

    await restore.start({});
    expect(place.phone.values, [
      [1],
    ]);
    expect(place.back, {
      'freed.jpg': _Place._hash([1]),
    });
  });

  test('what could not be restored is said also after the run, and can be tried again', () async {
    final id = place.add('a.jpg', [1, 2, 3]);
    place.damaged.add(id);
    await restore.start({'Galaxy S25'});
    expect(restore.state.isActive, isFalse);
    expect(restore.state.problems, {id});

    restore = open();
    expect((await restore.overview()).problems, 1);

    place.damaged.clear();
    await restore.retry();
    expect((restore.state.done, place.phone.length), (1, 1));
    expect(restore.state.problems, isEmpty);
  });

  test('Download brings just what is asked for, whatever the restore is set to', () async {
    final asked = place.add('a.jpg', [1]);
    place.add('b.jpg', [2]);
    final steps = <(int, int)>[];

    expect(await restore.bring({asked, 'not in Drime'}, progress: (done, total) => steps.add((done, total))), (
      saved: 1,
      failed: 1,
      isShort: false,
    ));
    expect(place.downloads, [asked]);
    expect(steps.last, (2, 2));
    expect(restore.state.isActive, isFalse);
  });

  test('Download loads nothing that does not fit', () async {
    place.free = RestoreRules.downloadMargin + 1;
    final id = place.add('a.jpg', [1]);
    expect(await restore.bring({id}), (saved: 0, failed: 0, isShort: true));
    expect(place.downloads, isEmpty);
  });

  test('a large file goes on where it broke off', () async {
    final data = List<int>.filled(RestoreRules.resumeFrom, 1);
    final id = place.add('film.mp4', data);
    place.breaking.add(id);
    await restore.start({'Galaxy S25'});
    expect(restore.waitsFor, RestoreWait.connection);

    place.isOnline = true;
    await restore.kick();
    expect(place.resumed, [id]);
    expect((restore.state.done, place.phone.values.single.length), (1, data.length));
  });

  test('a large file that arrived whole before the app ended is saved without another download', () async {
    final data = List<int>.filled(RestoreRules.resumeFrom, 1);
    final id = place.add('film.mp4', data);
    await Directory('${directory.path}/parts').create();
    await File('${directory.path}/parts/$id').writeAsBytes(data);

    await restore.start({'Galaxy S25'});

    expect(place.downloads, isEmpty);
    expect((restore.state.done, restore.failed, place.phone.values.single.length), (1, 0, data.length));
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
