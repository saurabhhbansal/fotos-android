import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/config/share_config.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

import '../test_utils.dart';

class _MockNativeSyncApi extends Mock implements NativeSyncApi {}

class _MockConnectivityApi extends Mock implements ConnectivityApi {}

class _MockSmartApi extends Mock implements SmartApi {}

class _MockPersistentStorage extends Mock implements PersistentStorage {}

class _MockStorageRepository extends Mock implements StorageRepository {}

class _TestAssetMediaRepository extends AssetMediaRepository {
  _TestAssetMediaRepository(
    super.nativeSyncApi,
    super.storageRepository,
    super.connectivity,
    super.phone,
    this.shareCall, {
    super.bytesInDrime,
  });

  final Completer<List<String>> shareCall;
  final cleanups = <List<FileSystemEntity>>[];
  final cleanupAfterShare = Completer<List<FileSystemEntity>>();

  final pauses = <Duration>[];
  void Function()? onPause;

  @override
  Future<void> pause(Duration duration) async {
    pauses.add(duration);
    onPause?.call();
  }

  @override
  Future<void> cleanupTempFiles(List<FileSystemEntity> tempFiles) async {
    cleanups.add(tempFiles);
    if (shareCall.isCompleted) {
      cleanupAfterShare.complete(tempFiles);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Drift db;
  late StoreService store;
  late Directory tempRoot;
  late _MockPersistentStorage persistentStorage;
  late _MockStorageRepository storage;
  late _MockConnectivityApi connectivity;
  late _MockSmartApi phone;
  late _TestAssetMediaRepository repository;
  late List<String> taskDirs;
  late Set<String> failedRemoteIds;
  late Completer<List<String>> shareCall;

  setUpAll(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    store = await StoreService.init(storeRepository: StoreRepository(db), listenUpdates: false);
    await SettingsRepository.ensureInitialized(db);
    await Store.put(StoreKey.serverEndpoint, 'https://example.com/api');
    // the downloader keeps the storage it gets on its first call. the default one spawns an isolate
    // that needs the real path_provider plugin, so a stub answers init and the resume data cleanup
    persistentStorage = _MockPersistentStorage();
    when(persistentStorage.initialize).thenAnswer((_) async {});
    when(() => persistentStorage.removeResumeData(any())).thenAnswer((_) async {});
    when(() => persistentStorage.removePausedTask(any())).thenAnswer((_) async {});
    await FileDownloader(persistentStorage: persistentStorage).ready;
  });

  tearDownAll(() async {
    await SettingsRepository.reset();
    await store.dispose();
    await db.close();
  });

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('immich-share-test');
    storage = _MockStorageRepository();
    connectivity = _MockConnectivityApi();
    phone = _MockSmartApi();
    shareCall = Completer<List<String>>();
    repository = _TestAssetMediaRepository(
      _MockNativeSyncApi(),
      storage,
      connectivity,
      phone,
      shareCall,
      bytesInDrime: (ids) async => ids.length * 100000000,
    );
    when(phone.freeSpace).thenAnswer((_) async => 5000000000);
    when(() => connectivity.getCapabilities()).thenAnswer((_) async => const [NetworkCapability.wifi]);
    taskDirs = [];
    failedRemoteIds = {};

    // keeps every temp path the code asks for inside this test's own folder
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => tempRoot.path,
    );
    // captures the file paths the share sheet would receive
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/share'),
      (call) async {
        final arguments = Map<Object?, Object?>.from(call.arguments as Map);
        shareCall.complete((arguments['paths']! as List).cast<String>());
        return 'success';
      },
    );
    // stands in for a real download, writes the file and reports the task status
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.bbflight.background_downloader'),
      (call) async {
        if (call.method != 'enqueue') {
          return true;
        }
        final args = call.arguments! as List;
        final task = Task.createFromJsonString(args.first as String) as DownloadTask;
        final file = File(await task.filePath());
        await file.parent.create(recursive: true);
        await file.writeAsString(task.taskId);
        final status = failedRemoteIds.any((id) => task.taskId.contains('-$id-'))
            ? TaskStatus.failed
            : TaskStatus.complete;
        if (status == TaskStatus.complete) {
          taskDirs.add(file.parent.path);
        }
        FileDownloader().downloaderForTesting.processStatusUpdate(TaskStatusUpdate(task, status));
        return true;
      },
    );
  });

  tearDown(() async {
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<({int count, int missing, List<String> names, List<String> paths})> share(
    WidgetTester tester,
    List<BaseAsset> assets, {
    ShareConfig options = const ShareConfig(),
    Completer<void>? cancelCompleter,
    TargetPlatform platform = TargetPlatform.android,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              context = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final result = await tester.runAsync(() async {
        final (shared: count, :missing) = await repository.shareAssets(
          assets,
          context,
          options: options,
          cancelCompleter: cancelCompleter,
        );
        if (cancelCompleter?.isCompleted ?? false) {
          return (count: count, missing: missing, names: <String>[], paths: <String>[]);
        }
        final paths = await shareCall.future;
        final cleaned = await repository.cleanupAfterShare.future;
        if (!options.needsProcessing) {
          expect(cleaned.map((entity) => entity.path), taskDirs);
        }
        return (count: count, missing: missing, names: paths.map(p.basename).toList(), paths: paths);
      });

      return result!;
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets('shares sanitized and fallback names then removes task directories', (tester) async {
    final assets = [
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'holiday/Photo 1 名字.jpg'),
      TestUtils.createRemoteAsset(id: 'remote-2').copyWith(name: ''),
      TestUtils.createRemoteAsset(id: 'remote-3').copyWith(name: r'\/'),
    ];

    final result = await share(tester, assets);

    expect(result.count, 3);
    expect(result.names, ['holiday_Photo 1 名字.jpg', 'remote-2', 'remote-3']);
  });

  testWidgets('fetches nothing when the copies do not fit on the phone', (tester) async {
    final assets = [for (var i = 0; i < 3; i++) TestUtils.createRemoteAsset(id: 'remote-$i')];
    // twice 300 MB, and 500 MB stay free
    when(phone.freeSpace).thenAnswer((_) async => 1100000000);
    Object? thrown;
    try {
      await share(tester, assets);
    } catch (error) {
      thrown = error;
    }
    final error = (tester.takeException() ?? thrown) as NotEnoughSpace;
    expect((error.need, error.free), (600000000, 1100000000));
    expect(taskDirs, isEmpty);
  });

  testWidgets('keeps the first copy and uses the first free ordinal for the next', (tester) async {
    final assets = [
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'IMG.jpg'),
      TestUtils.createRemoteAsset(id: 'remote-2').copyWith(name: 'IMG (1).jpg'),
      TestUtils.createRemoteAsset(id: 'remote-3').copyWith(name: 'IMG.jpg'),
    ];

    final result = await share(tester, assets);

    expect(result.count, 3);
    expect(result.names, ['IMG.jpg', 'IMG (1).jpg', 'IMG (2).jpg']);
  });

  testWidgets('keeps mixed local and remote paths distinct', (tester) async {
    final localFile = File(p.join(tempRoot.path, 'local', 'IMG.jpg'));
    localFile.parent.createSync();
    localFile.writeAsStringSync('local');
    when(() => storage.getFileForAsset('local-1')).thenAnswer((_) async => localFile);
    final assets = [
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'IMG.jpg'),
      TestUtils.createLocalAsset(id: 'local-1').copyWith(name: 'IMG.jpg'),
    ];

    final result = await share(tester, assets);

    expect(result.count, 2);
    expect(result.names, ['IMG (1).jpg', 'IMG.jpg']);
    expect(localFile.existsSync(), isTrue);
  });

  testWidgets('does not count failed downloads when adding ordinals', (tester) async {
    failedRemoteIds.add('remote-1');
    final assets = [
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'IMG.jpg'),
      TestUtils.createRemoteAsset(id: 'remote-2').copyWith(name: 'IMG.jpg'),
    ];

    final result = await share(tester, assets);

    expect(result.count, 1);
    expect(result.names, ['IMG.jpg']);
  });

  testWidgets('cleans the current iOS temp file when cancelled during retrieval', (tester) async {
    final cancellation = Completer<void>();
    final localFile = File(p.join(tempRoot.path, 'local', 'IMG.jpg'));
    localFile.parent.createSync();
    localFile.writeAsStringSync('local');
    when(() => storage.getFileForAsset('local-1')).thenAnswer((_) async {
      cancellation.complete();
      return localFile;
    });
    final asset = TestUtils.createLocalAsset(id: 'local-1').copyWith(name: 'IMG.jpg');

    final result = await share(tester, [asset], cancelCompleter: cancellation, platform: TargetPlatform.iOS);

    expect(result.count, 0);
    expect(result.names, isEmpty);
    expect(shareCall.isCompleted, isFalse);
    expect(repository.cleanups.singleOrNull, [localFile]);
  });

  testWidgets('tries again, waits for the connection, and says how many are missing', (tester) async {
    failedRemoteIds.addAll(['remote-1', 'remote-2']);
    var isOnline = false;
    when(
      () => connectivity.getCapabilities(),
    ).thenAnswer((_) async => isOnline ? const [NetworkCapability.wifi] : const []);
    repository.onPause = () {
      // without a connection no try is counted
      if (repository.pauses.length == 20) {
        isOnline = true;
        failedRemoteIds.remove('remote-1');
      }
    };

    final result = await share(tester, [
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'IMG.jpg'),
      TestUtils.createRemoteAsset(id: 'remote-2').copyWith(name: 'IMG 2.jpg'),
    ]);

    expect((result.count, result.missing), (1, 1));
    expect(repository.pauses.skip(20).map((pause) => pause.inSeconds), [2, 4, 8, 10]);
  });

  testWidgets('a file of the phone that can’t be read comes from Drime', (tester) async {
    when(() => storage.getFileForAsset('local-1')).thenAnswer((_) async => null);
    final result = await share(tester, [
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'IMG.jpg', localId: 'local-1'),
    ]);
    expect(result.names, ['IMG.jpg']);
  });

  testWidgets('an edited photo has the ending of its picture, the unedited one its own', (tester) async {
    final assets = [
      for (final name in ['a.HEIC', 'b.png', 'c.dng', 'b.HEIC'])
        TestUtils.createRemoteAsset(id: name).copyWith(name: name, isEdited: true),
    ];
    expect((await share(tester, assets)).names, ['a.jpg', 'b.jpg', 'c.jpg', 'b (1).jpg']);
  });

  testWidgets('the unedited original has its own name', (tester) async {
    final result = await share(tester, [
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'a.HEIC', isEdited: true),
    ], options: const ShareConfig(unedited: true));
    expect(result.names, ['a.HEIC']);
  });

  testWidgets('what can’t be freed of its place is not shared', (tester) async {
    final original = File(p.join(tempRoot.path, 'local', 'IMG.heic'));
    original.parent.createSync();
    original.writeAsStringSync('local');
    when(() => storage.getFileForAsset('local-1')).thenAnswer((_) async => original);
    when(() => phone.sharePicture(any(), any(), any(), any(), any())).thenAnswer((call) async {
      final path = call.positionalArguments.first as String;
      return path == original.path
          ? (File('${call.positionalArguments[1]}/shared.jpg')..writeAsStringSync('clean')).path
          : null;
    });
    final video = File(p.join(tempRoot.path, 'local', 'clip.mp4'));
    await tester.runAsync(() => File('test/drime/fixtures/video.mp4').copy(video.path));
    final before = video.readAsBytesSync();
    when(() => storage.getFileForAsset('local-2')).thenAnswer((_) async => video);

    final result = await share(tester, [
      TestUtils.createLocalAsset(id: 'local-1').copyWith(name: 'IMG.heic'),
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'IMG 2.heic'),
      TestUtils.createLocalAsset(id: 'local-2').copyWith(name: 'clip.mp4', type: AssetType.video),
    ], options: const ShareConfig(location: false));

    expect((result.count, result.missing), (2, 1));
    expect(result.names, ['IMG.jpg', 'clip.mp4']);
    verify(() => phone.sharePicture(original.path, any(), false, true, false)).called(1);
    expect(original.readAsStringSync(), 'local');
    expect(video.readAsBytesSync(), before, reason: 'the original is never changed');
  });

  test('removes the share downloads and records a killed app left behind', () async {
    final shareRecord = TaskRecord(
      DownloadTask(
        taskId: 'share-original-remote-1-1',
        url: 'https://example.com',
        filename: 'IMG.jpg',
        directory: 'share-original-remote-1-1',
        baseDirectory: BaseDirectory.temporary,
        group: kShareDownloadGroup,
      ),
      TaskStatus.complete,
      1,
      0,
    );
    final livePhotoRecord = TaskRecord(
      DownloadTask(taskId: 'remote-2', url: 'https://example.com', filename: 'IMG.mov', group: kDownloadGroupLivePhoto),
      TaskStatus.complete,
      1,
      0,
    );
    final records = {shareRecord.taskId: shareRecord, livePhotoRecord.taskId: livePhotoRecord};
    when(persistentStorage.retrieveAllTaskRecords).thenAnswer((_) async => records.values.toList());
    when(persistentStorage.retrieveAllPausedTasks).thenAnswer((_) async => []);
    when(() => persistentStorage.removeTaskRecord(any())).thenAnswer((invocation) async {
      records.remove(invocation.positionalArguments.single);
    });
    final shareFile = File(await shareRecord.task.filePath())..createSync(recursive: true);
    final livePhotoFile = File(await livePhotoRecord.task.filePath())..createSync(recursive: true);

    await AssetMediaRepository(_MockNativeSyncApi(), storage, connectivity, phone).cleanupStaleShareFiles();

    expect(shareFile.parent.existsSync(), isFalse);
    expect(livePhotoFile.existsSync(), isTrue);
    expect(records.values, [livePhotoRecord]);
  });
}
