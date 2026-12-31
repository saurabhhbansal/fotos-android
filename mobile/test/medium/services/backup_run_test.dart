import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/local/backed_up_asset.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_rules.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/backup_gate.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/utils/option.dart';
import 'package:mocktail/mocktail.dart';

import '../../api.mocks.dart';
import '../../fixtures/asset.stub.dart';
import '../../infrastructure/repository.mock.dart';
import '../../mocks/asset_entity.mock.dart';
import '../../repository.mocks.dart';
import '../../service.mocks.dart';
import '../repository_context.dart';

/// Whole runs of the backup over a real database, with a phone and a Drime that are made up
void main() {
  late MediumRepositoryContext ctx;
  late String userId;
  late String albumId;
  late List<String> sent;

  /// What Drime answers for an item. Without one it takes it.
  late Map<String, FutureOr<UploadResult> Function()> answers;

  /// How the phone reads an item. Without one it does so at once.
  late Map<String, Future<HashResult?> Function()> reads;
  late bool isUnsure;

  /// Completes when the sending of an item is to stop
  late Map<String, Future<void>> cancelOf;
  late bool isCharging;
  late List<NetworkCapability> network;
  late ForegroundUploadService sut;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerFallbackValue(File('file'));
    registerFallbackValue(LocalAssetStub.image1);
  });

  Future<void> add(String id, {int day = 1, int seconds = 0, bool isRead = false}) async {
    await ctx.newLocalAsset(
      id: id,
      name: '$id.jpg',
      checksum: isRead ? 'sha-$id' : null,
      checksumOption: isRead ? null : const Option.none(),
      createdAt: DateTime(2026, 1, day),
      type: seconds > 0 ? AssetType.video : AssetType.image,
      durationMs: seconds * 1000,
    );
    await ctx.newLocalAlbumAsset(albumId: albumId, assetId: id);
  }

  setUp(() async {
    ctx = MediumRepositoryContext();
    await SettingsRepository.ensureInitialized(ctx.db);
    userId = (await ctx.newUser()).id;
    await ctx.newAuthUser(id: userId);
    albumId = (await ctx.newLocalAlbum(backupSelection: BackupSelection.selected)).id;
    cancelOf = {};
    (sent, answers, reads, isUnsure) = ([], {}, {}, false);
    (isCharging, network) = (true, [NetworkCapability.unmetered]);
    addTearDown(SettingsRepository.reset);

    final (uploads, storage) = (MockUploadRepository(), MockStorageRepository());
    final (connectivity, media, assets) = (MockConnectivityApi(), MockAssetMediaRepository(), MockAssetService());
    final local = LocalAssetRepository(ctx.db);
    final entity = MockAssetEntity();
    when(() => entity.isLivePhoto).thenReturn(false);
    when(storage.clearCache).thenAnswer((_) async {});
    when(() => storage.getAssetEntityForAsset(any())).thenAnswer((_) async => entity);
    when(() => storage.isAssetAvailableLocally(any())).thenAnswer((_) async => true);
    when(
      () => storage.getFileForAsset(any()),
    ).thenAnswer((call) async => File('/phone/${call.positionalArguments.single}.jpg'));
    when(() => media.getOriginalFilename(any())).thenAnswer((_) async => null);
    when(connectivity.getCapabilities).thenAnswer((_) async => network);
    when(() => assets.getLocalAsset(any())).thenAnswer((call) => local.get(call.positionalArguments.single as String));
    when(
      () => assets.stackEditedUpload(any(), any(), any(), isStacked: any(named: 'isStacked')),
    ).thenAnswer((_) async {});
    when(() => assets.getPreviousVersion(any())).thenAnswer((_) async => null);
    when(
      () => uploads.uploadFile(
        file: any(named: 'file'),
        originalFileName: any(named: 'originalFileName'),
        fields: any(named: 'fields'),
        cancelToken: any(named: 'cancelToken'),
        onProgress: any(named: 'onProgress'),
        logContext: any(named: 'logContext'),
      ),
    ).thenAnswer((call) async {
      final fields = call.namedArguments[#fields] as Map<String, String>;
      final id = fields['localId']!;
      if (call.namedArguments[#cancelToken] case final Completer<void> token) {
        cancelOf[id] = token.future;
      }
      final result = await (answers[id]?.call() ?? UploadResult.success(remoteAssetId: 'remote-$id'));
      if (result.isSuccess) {
        expect(fields['checksum'], 'sha-$id');
        sent.add(id);
        await ctx.newRemoteAsset(id: 'remote-$id', ownerId: userId, checksum: fields['checksum']);
      }
      return result;
    });

    sut = ForegroundUploadService(
      uploads,
      storage,
      ctx.db.backupRepository,
      BackupGate(connectivity, isCharging: () async => isCharging),
      media,
      assets,
      isUnsure: () async => isUnsure,
      hash: (id) async {
        final read = reads[id];
        final result = read == null ? HashResult(assetId: id, hash: 'sha-$id') : await read();
        if (result?.hash case final hash?) {
          await local.updateHashes({id: hash});
        }
        return result;
      },
    );
  });

  tearDown(() => ctx.dispose());

  Future<bool> run({
    bool inBackground = true,
    Completer<void>? cancel,
    UploadCallbacks? callbacks,
    bool isAsked = false,
    bool Function()? isTimeUp,
  }) => sut.uploadCandidates(
    userId,
    cancel ?? Completer(),
    isAsked: () => isAsked,
    isTimeUp: isTimeUp,
    useSequentialUpload: inBackground,
    callbacks: callbacks ?? const UploadCallbacks(),
  );

  test('a very large file that is still being read holds up nothing else', () async {
    final large = Completer<HashResult?>();
    reads['large'] = () => large.future;
    await add('large', day: 28, seconds: 7200);
    for (var i = 1; i <= 12; i++) {
      await add('small-$i', day: i);
    }

    final whole = run(inBackground: false);
    while (sent.length < 12) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(sent, isNot(contains('large')));

    large.complete(HashResult(assetId: 'large', hash: 'sha-large'));
    expect(await whole, isTrue);
    expect(sent.last, 'large');
  });

  test('in the background photos go first, the newest before the others, and long videos last', () async {
    await add('film', day: 9, seconds: 900);
    await add('old', day: 2);
    await add('clip', day: 8, seconds: 5);
    await add('new', day: 7, isRead: true);
    expect(await run(), isTrue);
    expect(sent, ['new', 'old', 'clip', 'film']);
  });

  test('what is taken while the backup runs goes along', () async {
    await add('first');
    answers['first'] = () async {
      await add('second');
      return UploadResult.success(remoteAssetId: 'remote-first');
    };
    await run();
    expect(sent, ['first', 'second']);
  });

  test('a file that cannot be sent is kept with its reason, costs no other photo and waits for its time', () async {
    await add('broken', day: 9);
    await add('fine');
    answers['broken'] = () => UploadResult.error(statusCode: 422, errorMessage: 'The file could not be read.');

    // nothing that another run right away would change
    expect(await run(), isTrue);
    expect(sent, ['fine']);
    final (:asset, :issue) = (await ctx.db.backupRepository.watchIssues(userId).first).single;
    expect((asset.id, issue.kind, issue.reason), ('broken', BackupIssueKind.file, 'The file could not be read.'));
    expect(issue.attempts, 1);

    answers.clear();
    await run();
    expect(sent, ['fine'], reason: 'not before 15 minutes');

    answers['broken'] = () => UploadResult.error(statusCode: 422, errorMessage: 'still');
    await run(isAsked: true);
    expect((await ctx.db.backupRepository.getIssues())['broken']?.attempts, 2, reason: 'tried at once when asked');
    answers.clear();

    await sut.uploadManual([asset.copyWith(checksum: 'sha-broken')]);
    expect(sent, ['fine', 'broken']);
    expect(await ctx.db.backupRepository.getIssues(), isEmpty);
  });

  test('a file that cannot be read is told as well', () async {
    reads['odd'] = () async => HashResult(assetId: 'odd', error: 'no');
    await add('odd');
    await add('fine', day: 2);
    expect(await run(), isTrue);
    expect(sent, ['fine']);
    expect((await ctx.db.backupRepository.getIssues())['odd']?.kind, BackupIssueKind.file);
  });

  test('without a connection the run ends after a few, and all of them are tried again at once', () async {
    for (var i = 1; i <= 9; i++) {
      await add('$i', day: i);
      answers['$i'] = () => UploadResult.error(statusCode: 0, errorMessage: 'Drime could not be reached.');
    }
    expect(await run(), isFalse);
    expect(await ctx.db.backupRepository.getIssues(), hasLength(4));

    answers.clear();
    expect(await run(), isTrue);
    expect(sent, hasLength(9));
    expect(await ctx.db.backupRepository.getIssues(), isEmpty);
  });

  test('when Drime is full nothing more is tried', () async {
    await add('1');
    await add('2');
    answers['1'] = answers['2'] = () => UploadResult.error(statusCode: 507, errorMessage: 'full');
    expect(await run(), isTrue);
    expect(await ctx.db.backupRepository.getIssues(), hasLength(1));
  });

  test('what was deleted in Drime is not sent again by itself, once its content is known', () async {
    await add('deleted');
    await ctx.db
        .into(ctx.db.backedUpAssetEntity)
        .insert(
          BackedUpAssetEntityCompanion.insert(accountId: userId, checksum: 'sha-deleted', remoteId: 'remote-deleted'),
        );
    final skipped = <String>[];
    expect(await run(callbacks: UploadCallbacks(onSkip: skipped.add)), isTrue);
    expect(sent, isEmpty);
    expect(skipped, ['deleted']);
  });

  test('what Drime has already counts as backed up without being sent', () async {
    await add('there');
    await ctx.newRemoteAsset(id: 'remote-there', ownerId: userId, checksum: 'sha-there');
    final done = <String>[];
    await run(callbacks: UploadCallbacks(onSuccess: (_, id) => done.add(id)));
    expect(sent, isEmpty);
    expect(done, ['remote-there']);
  });

  test('a run that is ended leaves the rest for the next one', () async {
    await add('1');
    await add('2');
    final cancel = Completer<void>();
    answers['2'] = answers['1'] = () {
      cancel.complete();
      return UploadResult.cancelled();
    };
    expect(await run(cancel: cancel), isFalse);
    expect(await ctx.db.backupRepository.getIssues(), isEmpty);
  });

  test('when the time is up the file on its way is finished and no other is begun', () async {
    await add('1');
    await add('2', day: 2);
    expect(await run(isTimeUp: () => sent.isNotEmpty), isFalse);
    expect(sent, ['2']);
    expect(await run(), isTrue);
    expect(sent, ['2', '1']);
  });

  test('nothing is sent while a folder to leave out cannot be seen', () async {
    await add('1');
    isUnsure = true;
    await run();
    expect(sent, isEmpty);
  });

  test('without a connection nothing is tried and nothing is marked', () async {
    await add('1');
    network = [];
    expect(await run(), isFalse);
    expect(sent, isEmpty);

    // lost while a photo is being sent
    network = [NetworkCapability.unmetered];
    final held = <String>[];
    answers['1'] = () {
      network = [];
      return UploadResult.error(statusCode: 0, errorMessage: 'Drime could not be reached.');
    };
    expect(await run(callbacks: UploadCallbacks(onWait: held.add)), isFalse);
    expect(held, ['1']);
    expect(await ctx.db.backupRepository.getIssues(), isEmpty);
  });

  test('a large file stops when Wi-Fi is gone, is no failure, and goes on once Wi-Fi is back', () async {
    await SettingsRepository.instance.write(.backupUseCellularForPhotos, true);
    await add('film', day: 9, seconds: 900);
    await add('photo');
    var tries = 0;
    answers['film'] = () async {
      if (++tries > 1) {
        return UploadResult.success(remoteAssetId: 'remote-film');
      }
      network = [NetworkCapability.cellular];
      await cancelOf['film']!;
      return UploadResult.cancelled();
    };
    answers['photo'] = () async {
      // (this one may use mobile data; meanwhile the film is stopped)
      while (!cancelOf.containsKey('film')) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await cancelOf['film']!;
      return UploadResult.success(remoteAssetId: 'remote-photo');
    };
    expect(await run(inBackground: false), isTrue);
    expect(sent, ['photo']);
    expect(tries, 1);
    expect(await ctx.db.backupRepository.getIssues(), isEmpty);

    network = [NetworkCapability.wifi, NetworkCapability.unmetered];
    expect(await run(), isTrue);
    expect(sent, ['photo', 'film']);
  });

  test('Data Saver holds back what mobile data was allowed for', () async {
    await SettingsRepository.instance.write(.backupUseCellularForPhotos, true);
    await add('1');
    network = [NetworkCapability.cellular, NetworkCapability.dataSaver];
    await run();
    expect(sent, isEmpty);
    network = [NetworkCapability.cellular];
    await run();
    expect(sent, ['1']);
  });

  test('pulling the cable ends the run after the present photo when the backup needs the charger', () async {
    await SettingsRepository.instance.write(.backupRequireCharging, true);
    await add('1', day: 2);
    await add('2');
    answers['1'] = () {
      isCharging = false;
      return UploadResult.success(remoteAssetId: 'remote-1');
    };
    expect(await run(), isFalse);
    expect(sent, ['1']);
    isCharging = true;
    expect(await run(), isTrue);
    expect(sent, ['1', '2']);
  });

  test('a pause holds the backup and ends by itself', () async {
    await add('1');
    await SettingsRepository.instance.write(.backupPausedUntil, DateTime.now().add(const Duration(hours: 1)));
    expect(await run(), isTrue);
    expect(sent, isEmpty);
    await SettingsRepository.instance.write(.backupPausedUntil, DateTime.now().subtract(const Duration(seconds: 1)));
    await run();
    expect(sent, ['1']);
  });

  test('whoever started the run hears once why it ended', () async {
    await add('1');
    await add('2');
    answers['1'] = answers['2'] = () => UploadResult.error(statusCode: 507, errorMessage: 'full');
    final ends = <(String, int?)>[];
    await run(inBackground: false, callbacks: UploadCallbacks(onEnd: (why, status) => ends.add((why.reason, status))));
    expect(ends, [('full', 507)]);
  });
}
