import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';
import 'package:immich_mobile/drime/small_copies.dart';

void main() {
  const camera = (id: '1', name: 'Camera');
  const messenger = (id: '2', name: 'Messenger');
  const copies = (id: '9', name: SmallCopies.folder);
  const all = [camera, messenger];

  Set<String> selected(BackupScope scope, [List<BackupFolder> folders = all]) => {
    for (final entry in scope.selections(folders).entries)
      if (entry.value == BackupSelection.selected) entry.key,
  };

  test('everything is backed up unless it is left out, also a folder made later', () {
    expect(selected(const BackupScope()), {'1', '2'});
    final scope = const BackupScope().pick(messenger, true, all);
    expect(selected(scope), {'1'});
    expect(scope.selections(all)['2'], BackupSelection.excluded);
    expect(selected(scope, [...all, (id: '3', name: 'New')]), {'1', '3'});
    expect(scope.pick(messenger, false, all), const BackupScope());
  });

  test('only what is chosen', () {
    final scope = const BackupScope(only: true).pick(camera, true, all);
    expect(const BackupScope(only: true).isEmpty, isTrue);
    expect(selected(const BackupScope(only: true)), isEmpty);
    expect(selected(scope, [...all, (id: '3', name: 'New')]), {'1'});
  });

  test('both lists survive changing between the two ways', () {
    final scope = const BackupScope()
        .pick(messenger, true, all)
        .copyWith(only: true)
        .pick(camera, true, all)
        .copyWith(only: false);
    expect(scope, const BackupScope(leftOut: [messenger], chosen: [camera]));
    expect(BackupScope.read(scope.write()), scope);
  });

  test('on a new phone a folder is found by its name, but not while the right one is there', () {
    const scope = BackupScope(leftOut: [messenger]);
    expect(selected(scope, [camera, (id: '7', name: 'Messenger')]), {'1'});
    expect(selected(scope, [...all, (id: '7', name: 'Messenger')]), {'1', '7'});
  });

  test('a choice that cannot be read backs up nothing', () {
    for (final text in ['', '{', '[]', '{"only":1}', '{"leftOut":[{"name":"x"}]}']) {
      expect(BackupScope.read(text)?.isEmpty, isTrue, reason: text);
    }
    expect(BackupScope.read(null), isNull);
    expect(BackupScope.read('{}'), const BackupScope());
  });

  test('ticked folders from before stay exactly the ones', () {
    LocalAlbum album(BackupFolder folder, BackupSelection selection) =>
        LocalAlbum(id: folder.id, name: folder.name, updatedAt: DateTime(2026), backupSelection: selection);
    final ticked = [album(camera, .selected), album(messenger, .none)];
    expect(BackupScope.ofFolders(ticked, isEnabled: true), const BackupScope(only: true, chosen: [camera]));
    expect(BackupScope.ofFolders(ticked, isEnabled: false), const BackupScope(only: true, chosen: [camera]));
    // the backup was on, but nothing was ticked: it does not start to send everything
    expect(BackupScope.ofFolders([album(camera, .none)], isEnabled: true)?.isEmpty, isTrue);
    expect(BackupScope.ofFolders([album(camera, .none)], isEnabled: false), isNull);
  });

  test('edited small copies go along with what is chosen until their folder is taken off', () {
    const folders = [...all, copies];
    const scope = BackupScope(only: true, chosen: [camera]);
    expect(selected(scope, folders), {'1', '9'});
    expect(selected(const BackupScope(only: true), folders), isEmpty);
    final without = scope.pick(copies, false, folders);
    expect(selected(without, folders), {'1'});
    expect(selected(without.pick(copies, true, folders), folders), {'1', '9'});
  });
}
