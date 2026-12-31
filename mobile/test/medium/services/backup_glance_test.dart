import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Table, TableInfo;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/repositories/backup.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/repositories/widget.repository.dart';
import 'package:immich_mobile/services/backup_glance.dart';
import 'package:mocktail/mocktail.dart';

import '../../unit/factories/user_factory.dart';
import '../repository_context.dart';

class _Widgets extends Mock implements WidgetRepository {}

void main() {
  late MediumRepositoryContext ctx;
  late Directory directory;
  late _Widgets widgets;
  late BackupGlance sut;
  late String userId;
  late String folder;
  var network = <NetworkCapability>[];
  var needsSignIn = false;

  // (there is one store for the whole app)
  setUpAll(() async {
    ctx = MediumRepositoryContext();
    await StoreService.init(storeRepository: StoreRepository(ctx.db), listenUpdates: false);
  });
  tearDownAll(() => ctx.dispose());

  setUp(() async {
    directory = await Directory.systemTemp.createTemp();
    await SettingsRepository.ensureInitialized(ctx.db);
    await SettingsRepository.instance.write(.backupEnabled, true);
    final user = UserFactory.createDto();
    userId = (await ctx.newUser(id: user.id)).id;
    await StoreService.I.put(StoreKey.currentUser, user);
    folder = (await ctx.newLocalAlbum(backupSelection: .selected)).id;
    widgets = _Widgets();
    when(() => widgets.refresh(any(), any())).thenAnswer((_) async {});
    network = [.wifi, .unmetered];
    needsSignIn = false;
    sut = BackupGlance(
      BackupRepository(ctx.db),
      widgets,
      directory: () async => directory,
      capabilities: () async => network,
      isCharging: () async => false,
      needsSignIn: () async => needsSignIn,
    );
  });

  tearDown(() async {
    await SettingsRepository.reset();
    for (final TableInfo<Table, Object?> table in [
      ctx.db.localAlbumEntity,
      ctx.db.localAssetEntity,
      ctx.db.remoteAssetEntity,
    ]) {
      await ctx.db.delete(table).go();
    }
    await directory.delete(recursive: true);
  });

  File file() => File('${directory.path}/backup-status.json');
  Map<String, dynamic> said() => jsonDecode(file().readAsStringSync()) as Map<String, dynamic>;
  (Object?, Object?, Object?) state() => (said()['state'], said()['reason'], said()['left']);

  Future<void> onPhone(String checksum) async {
    final photo = await ctx.newLocalAsset(checksum: checksum);
    await ctx.newLocalAlbumAsset(albumId: folder, assetId: photo.id);
  }

  test('what is left, what is done, and why it waits', () async {
    await onPhone('a');
    await sut.tell(isWorking: true);
    expect(state(), ('working', null, 1));
    expect((said()['saved'], said()['checked']), (0, null));

    network = [.cellular];
    await sut.tell();
    expect(state(), ('waiting', 'wifi', 1));
    network = [.unmetered];
    await SettingsRepository.instance.write(.backupRequireCharging, true);
    await sut.tell();
    expect(state(), ('waiting', 'charger', 1));

    await ctx.newRemoteAsset(ownerId: userId, checksum: 'a');
    await sut.tell(isChecked: true);
    expect(state(), ('upToDate', null, 0));
    expect(said()['saved'], 1);
    final checked = said()['checked'] as int;
    expect(DateTime.now().millisecondsSinceEpoch - checked, lessThan(60000));
    // that nothing is left is no new look at Drime
    await sut.tell();
    expect(said()['checked'], checked);
  });

  test('off, nothing chosen, and a sign-in that has ended', () async {
    needsSignIn = true;
    await sut.tell();
    expect(state(), ('problem', 'signIn', 0));
    await ctx.db.delete(ctx.db.localAlbumEntity).go();
    await sut.tell();
    expect(state(), ('off', 'nothingChosen', 0));
    await SettingsRepository.instance.write(.backupEnabled, false);
    await sut.tell();
    expect(state(), ('off', null, 0));
  });

  test('the widget is drawn again only when something changed, and shows nothing after signing out', () async {
    await sut.tell();
    await sut.tell();
    verify(() => widgets.refresh(kBackupWidget.$1, kBackupWidget.$2)).called(1);
    await sut.clear();
    expect(file().existsSync(), isFalse);
    verify(() => widgets.refresh(any(), any())).called(1);
    await StoreService.I.delete(StoreKey.currentUser);
    await sut.tell(isWorking: true);
    expect(file().existsSync(), isFalse);
  });
}
