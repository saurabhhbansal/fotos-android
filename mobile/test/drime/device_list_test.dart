import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/device_list.dart';

/// The same rules as in the iPhone app (`scripts/check-devices.swift` and `check-location.swift` there)
void main() {
  DeviceEntry device(String id, {int? folder, String? path, double at = 100, double changed = 100}) {
    final entry = DeviceEntry.fresh(id, platform: 'ios', name: id, model: 'm', now: changed);
    if (folder != null) {
      entry.take(folder, path ?? 'Camera uploads/$folder', now: at);
    } else if (path != null) {
      entry
        ..folderPath = path
        ..claimedAt = at;
    }
    return entry;
  }

  DeviceList list(List<DeviceEntry> devices) {
    final list = DeviceList();
    devices.forEach(list.add);
    return list;
  }

  DeviceList? read(String text) {
    try {
      return DeviceList.read(jsonDecode(text));
    } on FormatException {
      return null;
    }
  }

  test('what another version wrote stays', () {
    final known = read('''
      {"version": 1, "later": {"a": [1, 2.5, null, true]}, "devices": [
        {"deviceId": "b", "platform": "ios", "displayName": "iPhone", "folderId": 7, "claimedAt": 5, "changedAt": 6.5, "new": "x"},
        {"platform": "ios"}, 3]}''')!;
    expect(known.devices, hasLength(1));
    expect((known['b']!.folderId, known['b']!.claimedAt, known['b']!.changedAt), (7, 5, 6.5));
    known.add(device('a'));
    final json = jsonDecode(jsonEncode(known.toJson())) as Map;
    expect(json['later'], {
      'a': [1, 2.5, null, true],
    });
    expect((json['devices'] as List).map((entry) => entry is Map ? entry['new'] : entry), [null, 'x', null, 3]);
    expect(jsonEncode(DeviceList.read(json)!.toJson()), jsonEncode(json));
    for (final bad in ['', '[]', '{}', '{"devices": 1}', 'x']) {
      expect(read(bad), null, reason: bad);
    }
  });

  test('copies of the list', () {
    expect(DeviceList.isFile('fotos-devices.json') && DeviceList.isFile('Fotos-Devices (1).json'), true);
    expect(DeviceList.isFile('fotos-devices-old.json'), false);
    List<DeviceEntry> one() => [device('a', changed: 10), device('b', folder: 1, changed: 30)];
    List<DeviceEntry> two() => [device('a', folder: 2, changed: 20), device('b', changed: 20)];
    final first = list(one())..addAll(list(two()));
    final second = list(two())..addAll(list(one()));
    expect((first['a']!.folderId, first['b']!.folderId), (2, 1));
    expect(jsonEncode(first.toJson()), jsonEncode(second.toJson()));
  });

  test('whose folder it is', () {
    final (a, b) = (device('a', folder: 1, at: 20), device('b', folder: 1, at: 10));
    expect(list([a, b]).ownerOf(a)?.id, 'b', reason: 'who came first');
    expect(list([a, b]).ownerOfFolder(1, '')?.id, 'b');
    final same = list([device('b', folder: 1, at: 10), device('a', folder: 1, at: 10)]);
    expect(same.ownerOf(same['b']!)?.id, 'a', reason: 'at the same time: the smaller ID');
    same.add(device('c', folder: 1, at: 50)..replaces = ['a', 'b']);
    expect(same.ownerOfFolder(1, '')?.id, 'c', reason: 'took their place');
    final both = list([
      device('x', folder: 9, at: 1)..replaces = ['y'],
      device('y', folder: 9, at: 2)..replaces = ['x'],
    ]);
    expect(both.ownerOfFolder(9, '')?.id, 'y', reason: 'both say so: the later one');
    final path = list([
      device('a', folder: 3, path: 'Camera uploads/Phone'),
      device('b', path: 'camera uploads/PHONE', at: 200),
    ]);
    expect(path.ownerOf(path['b']!)?.id, 'a', reason: 'by path where an ID is missing');
    final two = list([
      device('a', folder: 3, path: 'Camera uploads/P'),
      device('b', folder: 4, path: 'Camera uploads/P'),
    ]);
    expect(two.ownerOf(two['b']!)?.id, 'b', reason: 'two IDs are two folders');
    expect(two.ownerOfFolder(99, ''), null);
    expect(two.ownerOf(device('q')), null);
    final elsewhere = list([device('b', path: 'P')..workspace = 5, device('a', path: 'P', at: 200)]);
    expect(elsewhere.ownerOf(elsewhere['a']!)?.id, 'a', reason: 'the same path in another workspace');
  });

  test('leaving and taking', () {
    final entry = device('a', folder: 1, at: 5)..take(1, 'New name', now: 50);
    expect((entry.claimedAt, entry.folderPath), (5, 'New name'), reason: 'renamed: still the same claim');
    entry.take(2, 'Other', now: 50);
    expect(entry.claimedAt, 50);
    expect(entry.earlierFolders, [1]);
    entry.take(1, 'New name', now: 60);
    expect(entry.earlierFolders, [2]);
    entry.leaveFolder();
    expect((entry.hasFolder, entry.claimedAt), (false, 0));
    expect(entry.earlierFolders, [2, 1]);
  });

  test('names and paths', () {
    expect(DeviceList.free('Pixel', ['iPad']), 'Pixel');
    expect(DeviceList.free('Pixel', ['pixel', 'Pixel (2)']), 'Pixel (3)');
    expect(LocationRules.typed(r' Photos \ My Backup/'), ['Photos', 'My Backup']);
    expect([
      LocationRules.typed(' / '),
      LocationRules.typed('a/.b'),
      LocationRules.typed('x' * 121),
    ], everyElement(null));
    expect(['2026', '1999'].every(LocationRules.isYear), true);
    expect(['1899', '20261', 'Pixel'].any(LocationRules.isYear), false);
    expect(LocationRules.shown(['Camera uploads', 'Pixel', '2026'], 'Camera uploads'), 'Pixel/2026');
    expect(LocationRules.shown(['Mine', 'Pixel'], 'Camera uploads'), 'Mine/Pixel');
    expect(LocationRules.match('pixel', ['PIXEL', 'pixel'], (name) => name), 'pixel');
    final places = LocationRules.union(
      const [BackupLocation(id: 2, path: 'Old'), BackupLocation(id: 1, path: 'A')],
      const [BackupLocation(id: 2, path: 'New', workspace: 3)],
    );
    expect([for (final place in places) (place.id, place.path, place.workspace)], [(1, 'A', 0), (2, 'New', 3)]);
  });

  test('what a device is called until its owner names it', () {
    String? name(String path) => DeviceList.nameOfFolder(path, 'Camera uploads');

    expect(name('Camera uploads/iPhone 17 Pro'), 'iPhone 17 Pro');
    expect(
      [name('Camera uploads/'), name('Family Photos/2025'), name('Camera uploads/Pixel/Trips')],
      [null, null, null],
    );
  });

  test('which device a file is of', () {
    final folders = DeviceFolders([
      (device: 'a', folder: 'Phone', isMine: true),
      (device: 'b', folder: 'Phone/iPad', isMine: false),
      (device: 'd', folder: '', isMine: false),
    ]);
    expect(
      [
        for (final path in ['Phone/2026/01', 'Phone/iPad/x', 'Phone 2', '']) folders.place(path)?.device,
      ],
      ['a', 'b', null, null],
    );
  });
}
