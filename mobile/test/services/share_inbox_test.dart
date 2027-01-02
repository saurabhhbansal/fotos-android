import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/share_inbox.dart';
import 'package:mocktail/mocktail.dart';

import '../api.mocks.dart';
import '../fixtures/user.stub.dart';

class _Upload extends Fake implements UploadRepository {
  final sent = <(String, Map<String, String>)>[];
  UploadResult answer = UploadResult.success(remoteAssetId: 'a');

  /// Files that get another answer than [answer]
  final answers = <String, UploadResult>{};

  @override
  Future<UploadResult> uploadFile({
    required File file,
    required String originalFileName,
    required Map<String, String> fields,
    required cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
  }) async {
    expect(file.existsSync(), isTrue);
    sent.add((originalFileName, fields));
    return answers[originalFileName] ?? answer;
  }
}

void main() {
  late Directory directory;
  late ShareInbox inbox;
  late _Upload upload;
  late ProviderContainer container;
  late List<NetworkCapability> network;

  setUpAll(() async {
    final db = Drift(NativeDatabase.memory());
    await StoreService.init(storeRepository: StoreRepository(db));
    await SettingsRepository.ensureInitialized(db);
    await Store.put(StoreKey.accessToken, 'secret');
    await Store.put(StoreKey.currentUser, UserStub.admin);
  });

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('share-inbox');
    inbox = ShareInbox(support: () async => directory);
    upload = _Upload();
    network = [.wifi, .unmetered];
    final connectivity = MockConnectivityApi();
    when(connectivity.getCapabilities).thenAnswer((_) async => network);
    container = ProviderContainer(
      overrides: [
        shareInboxProvider.overrideWithValue(inbox),
        uploadRepositoryProvider.overrideWithValue(upload),
        connectivityApiProvider.overrideWithValue(connectivity),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    directory.deleteSync(recursive: true);
  });

  File shared(String name, [int size = 3]) => File('${directory.path}/$name')..writeAsBytesSync(List.filled(size, 1));
  ShareInboxSender sender() => container.read(waitingSharesProvider.notifier);

  test('a file is kept until Drime has it', () async {
    final source = shared('IMG_1.jpg')..setLastModifiedSync(DateTime.utc(2026, 7, 4));
    await sender().put(source);
    expect(source.existsSync(), isFalse, reason: 'moved, not stored twice');
    expect(container.read(waitingSharesProvider), 1);

    upload.answer = UploadResult.error(statusCode: 0, errorMessage: 'offline');
    await sender().send();
    expect(await inbox.list(), hasLength(1));

    upload.answer = UploadResult.success(remoteAssetId: 'a');
    await sender().send();
    expect(await inbox.list(), isEmpty);
    expect(container.read(waitingSharesProvider), 0);
    expect(upload.sent.last.$1, 'IMG_1.jpg');
    expect(upload.sent.last.$2, {'album': 'Shared', 'fileModifiedAt': '2026-07-04T00:00:00.000Z'});
    expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('a file for another account stays, one from before the sign-in goes to whoever signs in', () async {
    await inbox.put(shared('other.jpg'), account: 'somebody else');
    await inbox.put(shared('mine.jpg'), account: UserStub.admin.id);
    await inbox.put(shared('nobody.jpg'));
    await sender().send();
    expect(upload.sent.map((file) => file.$1), ['mine.jpg', 'nobody.jpg']);
    expect((await inbox.list()).single.name, 'other.jpg');
    expect(container.read(waitingSharesProvider), 0, reason: 'not of this account');
    expect((await sender().sendOne((await inbox.list()).single)).isCancelled, isTrue);
  });

  test('large files wait for Wi-Fi, small ones do not', () async {
    await inbox.put(shared('long.mp4', 6 << 20));
    await inbox.put(shared('small.jpg'));
    network = [.cellular];
    await sender().send();
    expect(upload.sent.map((file) => file.$1), ['small.jpg']);
    network = [];
    await sender().send();
    expect(upload.sent, hasLength(1));
    network = [.wifi, .unmetered];
    await sender().send();
    expect(await inbox.list(), isEmpty);
  });

  test('one that keeps failing without a reason does not hold up the others', () async {
    for (final name in ['bad.jpg', 'second.jpg', 'third.jpg']) {
      await inbox.put(shared(name));
    }
    upload.answers['bad.jpg'] = UploadResult.error(errorMessage: 'interrupted');
    await sender().send();
    expect((await inbox.list()).single.name, 'bad.jpg');
  });

  test('without a connection it gives up after a few', () async {
    for (var i = 0; i < 5; i++) {
      await inbox.put(shared('$i.jpg'));
    }
    upload.answer = UploadResult.error(statusCode: 0, errorMessage: 'offline');
    await sender().send();
    expect(upload.sent, hasLength(3));
    expect(await inbox.list(), hasLength(5));
  });

  test('one that Drime refuses does not hold up the others, and a damaged note is passed over', () async {
    await inbox.put(shared('bad.jpg'));
    await inbox.put(shared('good.jpg'));
    File('${directory.path}/share-inbox/x.json').writeAsStringSync('{');
    upload.answer = UploadResult.error(statusCode: 422, errorMessage: 'no');
    await sender().send();
    expect(upload.sent, hasLength(2));
    expect(await inbox.list(), hasLength(2));
  });
}
