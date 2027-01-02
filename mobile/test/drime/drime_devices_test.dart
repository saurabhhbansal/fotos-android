import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/device_list.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_devices.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';

import 'fake_drime.dart';
import 'memory_store.dart';

/// One phone with the app, as it is after a start
class _Phone {
  final DrimeLibrary library;
  final Directory directory;

  _Phone(this.library, this.directory);

  DrimeDevices get devices => library.devices;

  Future<DrimeEntry> send(String name, List<int> data, {String? album}) => library.backUp((
    file: File('${directory.path}/$name')..writeAsBytesSync(data),
    name: name,
    album: album,
    taken: DateTime.utc(2026, 7, 4),
    latitude: null,
    longitude: null,
    width: null,
    height: null,
    checksum: null,
    isDated: true,
  ));

  Future<void> refresh() => library.refresh(force: true);
}

void main() {
  late FakeDrime drime;
  late Directory base;
  late DateTime now;
  var starts = 0;

  setUp(() async {
    drime = FakeDrime();
    await drime.start();
    base = await Directory.systemTemp.createTemp('drime-devices');
    now = DateTime.utc(2026, 12, 31, 12);
  });

  tearDown(() async {
    await drime.stop();
    await base.delete(recursive: true);
    expect(drime.refused, isEmpty);
    expect(drime.erased, isEmpty);
  });

  /// [name]: also that of its directory, so that the same one starts again with what it had. [account]: null before it is
  /// known whose library it is
  Future<_Phone> phone(
    String name, {
    String? id = 'id',
    String device = 'Pixel 8',
    int? account,
    bool isBackupOn = false,
    Iterable<String> hashes = const [],
  }) async {
    final directory = Directory('${base.path}/$name')..createSync();
    final api = DrimeApi(
      MemoryStore(
        DrimeTokens(
          access: drime.access,
          refresh: drime.refresh,
          expires: DateTime.now().add(const Duration(hours: 1)),
          scope: 'files.write folders.write workspaces.read',
        ),
      ),
      site: drime.site,
      backoff: (_) => Duration.zero,
    );
    // (times of two devices are never the same)
    final offset = Duration(milliseconds: ++starts);
    final library = DrimeLibrary(
      api,
      device: device,
      model: 'Google Pixel 8',
      deviceId: () async => id == 'id' ? 'id-$name' : id,
      hashes: () => hashes,
      isBackupOn: () => isBackupOn,
      directory: directory,
      now: () => now.add(offset),
    );
    await library.load(account);
    addTearDown(library.close);
    return _Phone(library, directory);
  }

  /// A phone on which somebody signed in and answered the question about the backup
  Future<_Phone> setUpPhone(String name, {String device = 'Pixel 8'}) async {
    final result = await phone(name, device: device);
    await result.devices.signedIn(7);
    await result.devices.answered();
    await result.refresh();
    return result;
  }

  /// The library as an earlier version left it, which knew no devices
  Future<void> leave(String name, FakeFile photo, String folder, {bool isFreed = false}) async {
    final directory = Directory('${base.path}/$name')..createSync();
    await File('${directory.path}/library.json').writeAsString(
      jsonEncode({
        'version': 2,
        'listed': now.millisecondsSinceEpoch,
        'files': [
          [photo.json, folder],
        ],
        'trash': const <Object>[],
        'freed': [if (isFreed) photo.id],
      }),
    );
  }

  DeviceList? stored() {
    final files = drime.files.values.where((file) => DeviceList.isFile(file.name) && !file.trashed);
    return files.isEmpty ? null : DeviceList.read(jsonDecode(utf8.decode(files.single.data)));
  }

  String pathOf(DrimeEntry entry) => drime.path(drime.files[entry.id]!);

  test('RAW files and videos of a camera arrive with their type and are in the library again', () async {
    final one = await setUpPhone('one');
    final raw = await one.send('DSC_1.ARW', [1, 2, 3]);
    final video = await one.send('00001.MTS', [4, 5, 6]);

    await one.refresh();

    expect(one.library.file(raw.id)?.isVideo, isFalse);
    expect(one.library.file(video.id)?.isVideo, isTrue);
    expect(drime.files[raw.id]?.mime, 'image/x-sony-arw');
    expect(drime.files[video.id]?.mime, 'video/mp2t');
  });

  test('two phones of the same model get a folder each, and nothing twice', () async {
    final one = await setUpPhone('one');
    expect(drime.files, isEmpty, reason: 'nothing is made before there is something to send');
    expect(pathOf(await one.send('a.jpg', [1], album: 'Paris')), 'Camera uploads/Pixel 8/Paris/a.jpg');
    expect(drime.named('Pixel 8').single.id, stored()!['id-one']!.folderId);

    final two = await phone('two');
    await two.devices.signedIn(7);
    await two.devices.look();
    expect((two.devices.isFurther, two.devices.others.single.name), (true, 'Pixel 8'));
    expect(stored()!['id-two'], null, reason: 'nothing is written before the person has answered');
    await two.devices.rename('Work phone');
    await two.devices.answered();
    await two.refresh();
    expect((stored()!['id-two']!.name, stored()!['id-two']!.hasFolder), ('Work phone', false));
    expect(stored()!['id-two']!.platform, 'android');

    final copy = await two.send('copy.jpg', [1]);
    expect(pathOf(copy), endsWith('Paris/a.jpg'), reason: 'the same content is backed up already');
    expect(two.devices.isClaimed, false);
    expect(pathOf(await two.send('a.jpg', [2])), 'Camera uploads/Work phone/a.jpg');
    await one.refresh();
    expect(
      [for (final choice in one.devices.choices) (choice.name, choice.isMine)],
      [('Pixel 8', true), ('Work phone', false)],
    );

    final three = await setUpPhone('three');
    expect(pathOf(await three.send('c.jpg', [3])), 'Camera uploads/Pixel 8 (2)/c.jpg');
    expect(stored()!.devices, hasLength(3));
    // not named by anybody: called like its folder, so that the two don't read as two things
    expect((three.devices.name, stored()!['id-three']!.name), ('Pixel 8 (2)', 'Pixel 8 (2)'));
    await three.devices.rename('Tablet in the kitchen');
    await three.refresh();
    expect(stored()!['id-three']!.name, 'Tablet in the kitchen');
  });

  group('an update from a version without devices', () {
    late FakeFile root;
    late FakeFile folder;
    late FakeFile photo;

    setUp(() {
      root = drime.folder('Camera uploads');
      folder = drime.folder('Pixel 8', root);
      photo = drime.file('a.jpg', folder, [1]);
    });

    test('goes on in its folder, and sends nothing again', () async {
      await leave('one', photo, 'Pixel 8');
      final one = await phone('one', account: 7, hashes: [DrimeItem.toBase64(photo.sha)]);
      expect(one.devices.isAsked, true, reason: 'who uses the app already is not asked');
      await one.refresh();
      expect(stored()!['id-one']!.folderId, folder.id);
      expect((await one.send('a.jpg', [1])).id, photo.id);
      expect(pathOf(await one.send('b.jpg', [2])), 'Camera uploads/Pixel 8/b.jpg');
      expect(drime.named('Pixel 8'), hasLength(1));
      expect(photo.trashed || folder.trashed, false);
    });

    test('also when everything it sent was freed, or only the switch is on', () async {
      await leave('one', photo, 'Pixel 8', isFreed: true);
      final one = await phone('one', account: 7);
      await one.refresh();
      expect(one.devices.ownFolder, 'Pixel 8');
      drime.files.removeWhere((_, file) => DeviceList.isFile(file.name));
      await leave('two', photo, 'Pixel 8');
      final two = await phone('two', account: 7, isBackupOn: true);
      await two.refresh();
      expect(two.devices.ownFolder, 'Pixel 8');
    });

    test('takes no folder it never sent anything to', () async {
      await leave('one', photo, 'Pixel 8');
      final one = await phone('one', account: 7);
      await one.refresh();
      expect(stored()!['id-one']!.hasFolder, false);
      expect(one.devices.loose, ['Pixel 8']);
      expect(pathOf(await one.send('b.jpg', [2])), 'Camera uploads/Pixel 8 (2)/b.jpg');
    });

    test('of two phones that shared one folder, the first keeps it', () async {
      await leave('one', photo, 'Pixel 8', isFreed: true);
      await leave('two', photo, 'Pixel 8', isFreed: true);
      await (await phone('one', account: 7)).refresh();
      final two = await phone('two', account: 7);
      await two.refresh();
      expect(stored()!['id-two']!.earlierFolders, [folder.id]);
      expect(pathOf(await two.send('b.jpg', [2])), 'Camera uploads/Pixel 8 (2)/b.jpg');
      expect((await two.send('a.jpg', [1])).id, photo.id);
      // the choice is remembered over a restart
      final again = await phone('two', account: 7);
      expect(again.devices.ownFolder, 'Pixel 8 (2)');
      expect(pathOf(await again.send('c.jpg', [3])), 'Camera uploads/Pixel 8 (2)/c.jpg');
    });
  });

  test('after a reinstall the phone finds its folder again', () async {
    final before = await setUpPhone('one');
    await before.send('a.jpg', [1]);
    await before.directory.delete(recursive: true);
    final after = await phone('one');
    await after.devices.signedIn(7);
    await after.devices.look();
    expect((after.devices.isFurther, after.devices.path), (false, 'Camera uploads/Pixel 8'));
    await after.devices.answered();
    expect(pathOf(await after.send('b.jpg', [2])), 'Camera uploads/Pixel 8/b.jpg');
  });

  test('a folder from before, and one of a phone that is replaced, are only taken when the person says so', () async {
    final root = drime.folder('Camera uploads');
    drime
      ..folder('Old', root)
      ..folder('2026', root);
    final one = await phone('one');
    await one.devices.signedIn(7);
    await one.devices.look();
    expect(one.devices.loose, ['Old'], reason: 'a year is not a phone');
    await one.devices.choose(0, ['Camera uploads', 'Old']);
    await one.devices.answered();
    expect(pathOf(await one.send('a.jpg', [1])), 'Camera uploads/Old/a.jpg');

    final two = await phone('two');
    await two.devices.signedIn(7);
    await two.devices.look();
    final old = two.devices.others.single;
    await expectLater(
      two.devices.choose(old.folderId!, old.folderPath!.split('/')),
      throwsA(isA<DrimeException>().having((error) => error.status, 'status', 409)),
    );
    await two.devices.choose(old.folderId!, old.folderPath!.split('/'), replaces: true);
    await two.devices.answered();
    expect(pathOf(await two.send('b.jpg', [2])), 'Camera uploads/Old/b.jpg');
    // the first one is used after all: it gets a new folder
    await one.refresh();
    expect(pathOf(await one.send('c.jpg', [3])), 'Camera uploads/Pixel 8/c.jpg');
    expect(stored()!['id-one']!.earlierFolders, [old.folderId]);
  });

  group('new files are sorted', () {
    test('as chosen, and what is in Drime already stays and is not sent twice', () async {
      final one = await setUpPhone('one');
      expect(pathOf(await one.send('a.jpg', [1], album: 'Paris')), 'Camera uploads/Pixel 8/Paris/a.jpg');
      await one.devices.sortInto(BackupFolders.month);
      expect(pathOf(await one.send('b.jpg', [2], album: 'Paris')), 'Camera uploads/Pixel 8/2026/07/b.jpg');
      expect(pathOf(await one.send('a.jpg', [1], album: 'Paris')), 'Camera uploads/Pixel 8/Paris/a.jpg');
      await one.devices.sortInto(BackupFolders.none);
      expect(pathOf(await one.send('c.jpg', [3], album: 'Paris')), 'Camera uploads/Pixel 8/c.jpg');
      expect((await phone('one')).devices.sort, BackupFolders.none, reason: 'also after a restart');
    });

    test('by month from the first file in a folder that is sorted like that', () async {
      final mine = drime.folder('Mine');
      drime.folder('2025', mine);
      final one = await setUpPhone('one');
      await one.devices.choose(mine.id, ['Mine']);
      expect(pathOf(await one.send('a.jpg', [1], album: 'Paris')), 'Mine/2026/07/a.jpg');
      expect(one.devices.sort, BackupFolders.month);
      // what the person chooses then counts
      await one.devices.sortInto(BackupFolders.album);
      expect(pathOf(await one.send('b.jpg', [2], album: 'Paris')), 'Mine/Paris/b.jpg');
      expect(pathOf(await (await phone('one')).send('c.jpg', [3], album: 'Paris')), 'Mine/Paris/c.jpg');
    });

    test('by month again after a reinstall, but an update keeps to albums', () async {
      final before = await setUpPhone('one');
      await before.devices.sortInto(BackupFolders.month);
      await before.send('a.jpg', [1]);
      await before.directory.delete(recursive: true);
      final after = await phone('one');
      await after.devices.signedIn(7);
      await after.devices.answered();
      await after.refresh();
      expect(pathOf(await after.send('b.jpg', [2], album: 'Paris')), 'Camera uploads/Pixel 8/2026/07/b.jpg');

      // what an earlier version saved says nothing about an order
      final file = File('${after.directory.path}/devices.json');
      final saved = (jsonDecode(file.readAsStringSync()) as Map<String, dynamic>)
        ..remove('sort')
        ..remove('isSortToFind');
      file.writeAsStringSync(jsonEncode(saved));
      final updated = await phone('one');
      await updated.refresh();
      expect(pathOf(await updated.send('c.jpg', [3], album: 'Paris')), 'Camera uploads/Pixel 8/Paris/c.jpg');
    });
  });

  group('a folder the person chose', () {
    late _Phone one;
    late FakeFile mine;
    late FakeFile chosen;

    setUp(() async {
      one = await setUpPhone('one');
      await one.send('a.jpg', [1]);
      mine = drime.folder('Mine');
      chosen = drime.folder('Phone', mine);
      drime.file('there.jpg', chosen, [9]);
      await one.devices.choose(chosen.id, ['Mine', 'Phone']);
      await one.refresh();
    });

    test('takes the new photos, the others stay, and every device knows it', () async {
      expect(pathOf(await one.send('b.jpg', [2], album: 'Paris')), 'Mine/Phone/Paris/b.jpg');
      await one.refresh();
      expect(
        one.library.items.map((item) => (item.folder, item.entry.name)),
        unorderedEquals([('Pixel 8', 'a.jpg'), ('Mine/Phone', 'there.jpg'), ('Mine/Phone/Paris', 'b.jpg')]),
      );
      expect(stored()!['id-one']!.folderPath, 'Mine/Phone');
      final two = await setUpPhone('two');
      expect(two.library.items, hasLength(3));

      // it may be moved and renamed
      final elsewhere = drime.folder('Elsewhere');
      chosen.parent = elsewhere.id;
      await one.refresh();
      expect(one.devices.path, 'Elsewhere/Phone');
      expect(pathOf(await one.send('c.jpg', [3])), 'Elsewhere/Phone/c.jpg');
      expect(stored()!['id-one']!.folderPath, 'Elsewhere/Phone');

      // the list of folders can't be read any more: what this phone knows stays
      drime.named('drime-photos-folders.json').where((file) => !file.trashed).single.trashed = true;
      await one.refresh();
      expect(one.library.items, hasLength(4));

      // and back to the folder from before
      await one.devices.chooseOwn();
      expect(pathOf(await one.send('d.jpg', [4])), 'Camera uploads/Pixel 8/d.jpg');
    });

    test('that is gone stops the backup instead of going elsewhere', () async {
      mine.trashed = true;
      await one.refresh();
      expect(one.devices.isMissing, true);
      final count = drime.files.length;
      await expectLater(
        one.send('b.jpg', [2]),
        throwsA(isA<DrimeException>().having((error) => error.status, 'status', DrimeException.folderIsGone)),
      );
      expect(drime.files, hasLength(count));
      mine.trashed = false;
      await one.refresh();
      expect(pathOf(await one.send('b.jpg', [2])), 'Mine/Phone/b.jpg');
    });

    test('is found again after a reinstall', () async {
      await one.send('b.jpg', [2]);
      await one.directory.delete(recursive: true);
      final after = await phone('one');
      await after.devices.signedIn(7);
      await after.devices.look();
      expect(after.devices.path, 'Mine/Phone');
      expect(pathOf(await after.send('c.jpg', [3])), 'Mine/Phone/c.jpg');
    });

    test('by two phones: the second one gets its own in there', () async {
      final two = await setUpPhone('two');
      // both chose it before the first upload
      await two.devices.choose(chosen.id, ['Mine', 'Phone']);
      await one.send('b.jpg', [2]);
      expect(pathOf(await two.send('c.jpg', [3])), 'Mine/Phone/Pixel 8/c.jpg');
      expect(two.devices.path, 'Mine/Phone/Pixel 8');
      expect(DrimeDevices.choiceOf('Mine/Phone/Pixel 8', two.devices.choices)?.isMine, true);
      expect(DrimeDevices.choiceOf('Mine/Phone', two.devices.choices)?.isMine, false);
    });
  });

  group('the list', () {
    late _Phone one;
    late FakeFile root;

    setUp(() async {
      one = await setUpPhone('one');
      await one.send('a.jpg', [1]);
      root = drime.named('Camera uploads').single;
    });

    FakeFile other(String name, Map<String, Object?> entry, {String file = 'fotos-devices (1).json'}) => drime.file(
      file,
      root,
      utf8.encode(
        jsonEncode({
          'version': 2,
          'devices': [
            {'deviceId': name, 'platform': 'ios', 'displayName': name, 'changedAt': 5, ...entry},
          ],
        }),
      ),
      mime: 'application/json',
    );

    test('two copies become one, with everything in it', () async {
      final copy = other('iPhone', {'later': true});
      await one.refresh();
      expect(copy.trashed, true);
      expect(stored()!.devices.map((device) => device.id), ['iPhone', 'id-one']);
      expect(stored()!['iPhone']!.raw['later'], true);
    });

    test('is not written while a copy can’t be loaded, and one that makes no sense is left alone', () async {
      final copy = other('iPhone', const {});
      drime.failures['file-entries/download/${copy.key}'] = List.filled(5, 500, growable: true);
      await one.devices.rename('New name');
      await one.refresh();
      expect(copy.trashed, false);
      expect(drime.files.values.where((file) => DeviceList.isFile(file.name) && !file.trashed), hasLength(2));
      await one.refresh();
      expect((copy.trashed, stored()!['id-one']!.name), (true, 'New name'));

      final broken = drime.file('fotos-devices (2).json', root, [1, 2], mime: 'application/json');
      await one.refresh();
      await one.refresh();
      expect(broken.trashed, false);
      expect(one.devices.others.single.id, 'iPhone');
    });

    test('an iPhone’s folder is its own, by its ID', () async {
      final iPhone = drime.folder('iPhone', root);
      drime.file('i.jpg', drime.folder('Paris', iPhone), [5]);
      other('iPhone', {
        'folderId': iPhone.id,
        'folderPath': 'Camera uploads/iPhone',
        'claimedAt': 1,
        'displayName': 'Anna',
      });
      await one.refresh();
      expect(one.devices.loose, isEmpty);
      expect(DrimeDevices.choiceOf('iPhone/Paris', one.devices.choices)?.name, 'Anna');
      expect(one.devices.ownFolder, 'Pixel 8');
    });
  });

  test('the folder of this phone was renamed or deleted in Drime', () async {
    final one = await setUpPhone('one');
    await one.send('a.jpg', [1]);
    final folder = drime.named('Pixel 8').single;
    drime.files[folder.id] = FakeFile(folder.id, 'My phone', folder.parent, folder: true);
    await one.refresh();
    expect(pathOf(await one.send('b.jpg', [2])), 'Camera uploads/My phone/b.jpg');
    expect(stored()!['id-one']!.folderPath, 'Camera uploads/My phone');
    drime.files[folder.id]!.trashed = true;
    await one.refresh();
    final sent = await one.send('c.jpg', [3]);
    expect((pathOf(sent), sent.parentId == folder.id), ('Camera uploads/My phone/c.jpg', false));
  });

  test('a library in a workspace is that workspace, and nothing else', () async {
    drime.workspaces[5] = 'Family';
    drime.file('mine.jpg', drime.folder('Pixel 8', drime.folder('Camera uploads')), [1]);
    final shared = drime.file('ours.jpg', drime.folder('iPhone', drime.folder('Camera uploads', null, 5)), [2]);
    final one = await phone('one');
    await one.devices.signedIn(7);
    final space = (await one.library.api.workspaces()).single;
    await one.devices.chooseLibrary(space);
    await one.devices.look();
    expect(one.devices.libraryName, 'Family');
    expect(one.devices.loose, ['iPhone']);
    await one.devices.answered();
    await one.refresh();
    expect(one.library.items.single.entry.id, shared.id);
    final sent = await one.send('mine.jpg', [1]);
    expect((drime.files[sent.id]!.space, pathOf(sent)), (5, 'Camera uploads/Pixel 8/mine.jpg'));
    expect((await one.send('ours.jpg', [2])).id, shared.id);
    expect(drime.files.values.where((file) => DeviceList.isFile(file.name)).map((file) => file.space).toSet(), {5});
    // and still after a restart, until the person signs out
    final again = await phone('one', account: 7);
    expect((again.library.api.workspace, again.library.api.personal.workspace), (5, 0));
    await again.refresh();
    expect(again.library.items, hasLength(2));
    await again.devices.signedOut();
    expect((again.library.api.workspace, again.devices.id), (0, 'id-one'));
    expect(again.devices.others, isEmpty);
  });

  test('a phone Android gives no ID makes one, and keeps it', () async {
    final one = await phone('one', id: null);
    final id = one.devices.id;
    expect(id, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    await one.devices.signedIn(7);
    expect((await phone('one')).devices.id, id);
  });

  test('files that came along from another phone are none of this one', () async {
    final one = await setUpPhone('one');
    await one.send('a.jpg', [1]);
    final other = await phone('one', id: 'another', account: 7);
    expect((other.devices.id, other.devices.ownFolder, other.devices.isAsked), ('another', null, false));
    expect(pathOf(await other.send('b.jpg', [2])), 'Camera uploads/Pixel 8 (2)/b.jpg');
  });
}
