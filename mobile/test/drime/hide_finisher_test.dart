import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/hide_finisher.dart';

class _Phone implements HidePlace {
  /// On this phone: file → its item in Drime
  final here = <String, String>{};
  final small = <String>{};

  /// Files that Drime has as they are here
  final inDrime = <String>{};
  final needsWifi = <String>{};
  var isOnline = true;
  var saysNo = false;
  var isTaking = true;
  var isUploading = true;
  final asked = <List<String>>[];
  final sent = <String>[];

  @override
  Future<bool> isReachable() async => isOnline;
  @override
  Future<Map<String, String>> files() async => {...here};
  @override
  Future<Set<String>> copies() async => {...small};

  @override
  Future<Set<String>> remove(List<String> localIds, {Map<String, String> uploaded = const {}}) async {
    asked.add(localIds);
    if (!isOnline) {
      throw const DrimeException(0, 'gone');
    }
    final confirmed = localIds.where(inDrime.contains).toSet();
    if (!saysNo) {
      here.removeWhere((id, _) => confirmed.contains(id));
    }
    return confirmed;
  }

  @override
  Future<Map<String, String>> send(Map<String, String> files, {Set<String>? wait}) async {
    final now = files.keys.where((id) => wait == null || !needsWifi.contains(id)).toList();
    wait?.addAll(files.keys.where(needsWifi.contains));
    sent.addAll(now);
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

  test('right after Hide it is not tried again', () async {
    hide('1');
    final sut = open()..postpone();
    await sut.resume();
    expect(phone.asked, isEmpty);
    expect(sut.count, 1);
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

  test('what the settings keep off mobile data waits for Wi-Fi, unless somebody asks', () async {
    hide('1', isInDrime: false);
    phone.needsWifi.add('1');
    final sut = open();
    await sut.resume();
    expect(phone.sent, isEmpty);
    expect(sut.reasons, [(trouble: HideTrouble.wifi, count: 1)]);

    await sut.tryAgain();
    expect(phone.here, isEmpty);
  });
}
