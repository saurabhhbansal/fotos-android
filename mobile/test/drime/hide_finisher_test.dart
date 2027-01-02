import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/hide_finisher.dart';

class _Phone implements HidePlace {
  /// On this phone: file → its item in Drime
  final here = <String, String?>{};
  final unpictured = <String>{};
  var showsWhileSending = false;
  var isBack = 0;
  final small = <String>{};

  /// Files that Drime has as they are here
  final inDrime = <String>{};
  final needsWifi = <String>{};
  var isOnline = true;
  var saysNo = false;
  var isTaking = true;
  var isUploading = true;
  var isCloudUnknown = false;
  final asked = <List<String>>[];
  final sent = <String>[];

  @override
  Future<bool> isReachable() async => isOnline;
  @override
  Future<Map<String, String?>> files() async => {...here};
  @override
  Future<Set<String>> copies() async => {...small};

  @override
  Future<int> putBack() async {
    isBack++;
    return 2;
  }

  @override
  Future<({Set<String> confirmed, Set<String> unpictured})> remove(
    List<String> localIds, {
    Map<String, String> uploaded = const {},
  }) async {
    asked.add(localIds);
    if (!isOnline) {
      throw const DrimeException(0, 'gone');
    }
    if (isCloudUnknown) {
      throw const DrimeException(DrimeException.unknownCloud, 'update');
    }
    final confirmed = localIds.where(inDrime.contains).toSet();
    if (!saysNo) {
      here.removeWhere((id, _) => confirmed.contains(id) && !unpictured.contains(id));
    }
    return (confirmed: confirmed, unpictured: unpictured.intersection(confirmed));
  }

  @override
  Future<Map<String, String>> send(Map<String, String?> files, {required Set<String> wait}) async {
    final now = files.keys.where((id) => !needsWifi.contains(id)).toList();
    wait.addAll(files.keys.where(needsWifi.contains));
    sent.addAll(now);
    if (showsWhileSending) {
      here.removeWhere((id, _) => now.contains(id));
    }
    if (!isUploading) {
      return const {};
    }
    if (isTaking) {
      inDrime.addAll(now);
    }
    return {for (final id in now) id: 'new-$id'};
  }

  @override
  Future<Set<String>> removeCopies(Set<String> remoteIds) async {
    asked.add(remoteIds.toList());
    return remoteIds.where((id) => id == 'edited').toSet();
  }
}

void main() {
  late Directory directory;
  late _Phone phone;
  late DateTime now;

  setUp(() {
    directory = Directory.systemTemp.createTempSync();
    phone = _Phone();
    now = DateTime(2026, 12, 30, 12);
  });

  tearDown(() => directory.deleteSync(recursive: true));

  HideFinisher open() => HideFinisher(phone, file: File('${directory.path}/hide.json'), now: () => now);

  void hide(String id, {bool isInDrime = true}) {
    phone.here[id] = 'remote-$id';
    if (isInDrime) {
      phone.inDrime.add(id);
    }
  }

  test('what Drime confirms goes, also a small copy', () async {
    hide('1');
    phone.small.add('edited');
    final sut = open();
    await sut.resume();
    expect(phone.here, isEmpty);
    expect(phone.sent, isEmpty);
    expect(sut.count, 1);
    expect(sut.reasons, [(trouble: HideTrouble.copy, count: 1)]);
  });

  test('a copy that is missing in Drime is sent before the file goes, and only once it is confirmed', () async {
    hide('1', isInDrime: false);
    hide('2', isInDrime: false);
    phone.isTaking = false;
    final sut = open();
    await sut.resume();
    expect(phone.sent, ['1', '2']);
    expect(phone.here.keys, ['1', '2']);
    expect(sut.reasons, [(trouble: HideTrouble.unconfirmed, count: 2)]);

    phone.isTaking = true;
    await sut.tryAgain();
    expect(phone.here, isEmpty);
    expect(sut.count, 0);
  });

  test('after a no it is not asked again before the folder is opened, also not after a new start', () async {
    hide('1');
    phone.saysNo = true;
    await open().resume();
    expect(phone.asked, hasLength(1));

    now = now.add(const Duration(days: 1));
    final sut = open();
    await sut.resume();
    expect(phone.asked, hasLength(1));
    expect(sut.reasons, [(trouble: HideTrouble.refused, count: 1)]);

    phone.saysNo = false;
    await sut.resume(isOpened: true);
    expect(phone.asked, hasLength(2));
    expect(sut.count, 0);
  });

  test('by itself at most every ten minutes, and what failed after six hours', () async {
    hide('1', isInDrime: false);
    phone.isUploading = false;
    final sut = open();
    await sut.resume();
    expect(sut.reasons, [(trouble: HideTrouble.upload, count: 1)]);
    expect(phone.asked, hasLength(1));

    hide('2');
    now = now.add(const Duration(minutes: 5));
    await sut.resume(isOpened: true);
    expect(phone.asked, hasLength(1));
    expect(sut.reasons, [(trouble: HideTrouble.notTried, count: 1), (trouble: HideTrouble.upload, count: 1)]);

    now = now.add(const Duration(minutes: 6));
    await sut.resume();
    expect(phone.asked.last, ['2']);

    now = now.add(const Duration(hours: 6));
    await sut.resume();
    expect(phone.asked.last, ['1']);

    await sut.tryAgain();
    expect(phone.asked, hasLength(4), reason: 'Try Again waits for nothing');
  });

  test('Hide takes them right away, but what has to be sent first waits for Wi-Fi', () async {
    phone.here['new'] = null;
    phone.needsWifi.add('new');
    final sut = open();
    expect(await sut.hide({'new'}, const {}), (files: 1, copies: 0));
    expect(phone.sent, isEmpty);
    expect(phone.asked, isEmpty, reason: 'what Drime does not have is not asked about before');
    expect(sut.reasons, [(trouble: HideTrouble.wifi, count: 1)]);
    // also when somebody asks once more, as on the iPhone
    await sut.tryAgain();
    expect(phone.sent, isEmpty);

    phone.needsWifi.clear();
    await sut.tryAgain();
    expect(phone.sent, ['new']);
    expect(phone.here, isEmpty);
  });

  test('Hide says what stays: a photo no picture could be kept of, and a small copy', () async {
    hide('1');
    phone.unpictured.add('1');
    phone.small.add('edited');
    final sut = open();
    expect(await sut.hide({'1'}, {'edited'}), (files: 1, copies: 1));
    expect(sut.reasons.map((reason) => reason.trouble), [HideTrouble.copy, HideTrouble.picture]);
  });

  test('a photo that is shown again while it is sent stays on the phone', () async {
    phone
      ..here['1'] = null
      ..showsWhileSending = true;
    await open().hide({'1'}, const {});
    expect(phone.sent, ['1']);
    expect(phone.asked, isEmpty);
  });

  test('Unhide brings photos back one round after the other', () async {
    final sut = open();
    expect(await Future.wait([sut.putBack(), sut.putBack()]), [2, 2]);
    expect(phone.isBack, 2);
  });

  test('without Drime nothing is given up: it is tried again at the next chance', () async {
    hide('1');
    phone.isOnline = false;
    final sut = open();
    await sut.resume();
    expect(sut.reasons, [(trouble: HideTrouble.offline, count: 1)]);

    phone.isOnline = true;
    now = now.add(const Duration(minutes: 11));
    await sut.resume();
    expect(phone.here, isEmpty);
  });

  test('a library on a cloud this version does not know keeps them, and says so', () async {
    hide('1');
    phone.isCloudUnknown = true;
    final sut = open();
    await sut.resume();
    expect(sut.reasons, [(trouble: HideTrouble.cloud, count: 1)]);
    expect(phone.here, isNotEmpty);
  });
}
