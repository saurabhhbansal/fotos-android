import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/services/background_upload.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/utils/upload_speed_calculator.dart';
import 'package:mocktail/mocktail.dart';

class MockForegroundUploadService extends Mock implements ForegroundUploadService {}

class MockBackgroundUploadService extends Mock implements BackgroundUploadService {}

class MockPhone extends Mock implements BackgroundWorkerFgService {}

void main() {
  late MockForegroundUploadService foregroundUploadService;
  late MockBackgroundUploadService backgroundUploadService;
  late BackupNotifier notifier;

  setUpAll(() {
    registerFallbackValue(Completer<void>());
    registerFallbackValue(const UploadCallbacks());
  });

  setUp(() {
    foregroundUploadService = MockForegroundUploadService();
    backgroundUploadService = MockBackgroundUploadService();
    notifier = BackupNotifier(foregroundUploadService, backgroundUploadService, UploadSpeedManager());
    addTearDown(() {
      if (notifier.mounted) {
        notifier.dispose();
      }
    });
  });

  /// [remainder] photos are left, named asset-0, asset-1, …
  void mockCounts({required int total, required int remainder, int processing = 0}) {
    when(() => foregroundUploadService.getBackupCounts('user-1')).thenAnswer(
      (_) async => (total: total, left: {for (var i = 0; i < remainder; i++) 'asset-$i'}, processing: processing),
    );
  }

  // Drives a backup run so we can grab the onSuccess callback the notifier wires up.
  Future<void Function(String, String)> startAndCaptureOnSuccess() async {
    void Function(String, String)? onSuccess;
    when(
      () => foregroundUploadService.uploadCandidates(
        any(),
        any(),
        isAsked: any(named: 'isAsked'),
        callbacks: any(named: 'callbacks'),
      ),
    ).thenAnswer((invocation) async {
      onSuccess = (invocation.namedArguments[#callbacks] as UploadCallbacks).onSuccess;
      return true;
    });
    await notifier.startForegroundBackup('user-1');
    return onSuccess!;
  }

  group('foreground backup counts', () {
    test('successes move one asset from remainder to backup', () async {
      mockCounts(total: 25, remainder: 25);
      final onSuccess = await startAndCaptureOnSuccess();

      for (var i = 0; i < 10; i++) {
        onSuccess('asset-$i', 'remote-$i');
      }

      expect(notifier.state.remainderCount, 15);
      expect(notifier.state.backupCount, 10);
      expect(notifier.state.backupCount + notifier.state.remainderCount, notifier.state.totalCount);
    });

    test('what one run sent is not counted again by the next, also before Drime was read', () async {
      // #26215: app pauses mid-backup, sync has not recorded the upload yet, so the
      // resumed run re-uploads the same asset and the server answers 200 duplicate.
      mockCounts(total: 1, remainder: 1);

      final firstRun = await startAndCaptureOnSuccess();
      firstRun('asset-0', 'remote-0');
      expect(notifier.state.remainderCount, 0);

      notifier.stopForegroundBackup(reason: "test");

      final resumedRun = await startAndCaptureOnSuccess();
      expect(notifier.state.remainderCount, 0);
      resumedRun('asset-0', 'remote-0');
      expect(notifier.state.remainderCount, 0);
      expect(notifier.state.backupCount, 1);
    });

    test('after Drime was read, the database alone says what is left', () async {
      mockCounts(total: 1, remainder: 1);
      (await startAndCaptureOnSuccess())('asset-0', 'remote-0');

      // edited since: the same photo is to be sent again
      notifier.readDrime();
      await notifier.getBackupStatus('user-1');

      expect(notifier.state.remainderCount, 1);
    });

    test('a photo taken while the run goes on does not stand in for one that is left', () async {
      mockCounts(total: 2, remainder: 2);
      final onSuccess = await startAndCaptureOnSuccess();

      onSuccess('asset-new', 'remote-new');
      onSuccess('asset-0', 'remote-0');
      onSuccess('asset-0', 'remote-0');

      expect(notifier.state.remainderCount, 1);
      expect(notifier.state.backupCount, 1);
    });

    test('a drifted counter state heals at run start', () async {
      mockCounts(total: 91, remainder: 7);
      notifier.state = notifier.state.copyWith(totalCount: 91, backupCount: 103, remainderCount: -12);

      await startAndCaptureOnSuccess();

      expect(notifier.state.totalCount, 91);
      expect(notifier.state.remainderCount, 7);
      expect(notifier.state.backupCount, 84);
    });

    test('on iOS uploads start only after the background queue is cancelled', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      mockCounts(total: 1, remainder: 1);
      final cancel = Completer<int>();
      when(() => backgroundUploadService.cancel()).thenAnswer((_) => cancel.future);
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          isAsked: any(named: 'isAsked'),
          callbacks: any(named: 'callbacks'),
        ),
      ).thenAnswer((_) async => true);

      final backup = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();
      verifyNever(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          isAsked: any(named: 'isAsked'),
          callbacks: any(named: 'callbacks'),
        ),
      );

      cancel.complete(0);
      await backup;
      verify(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          isAsked: any(named: 'isAsked'),
          callbacks: any(named: 'callbacks'),
        ),
      ).called(1);
    });

    test('a start while the backup runs joins it instead of throwing away what is on its way', () async {
      mockCounts(total: 2, remainder: 2);
      final end = Completer<bool>();
      final tokens = <Completer<void>>[];
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          isAsked: any(named: 'isAsked'),
          callbacks: any(named: 'callbacks'),
        ),
      ).thenAnswer((invocation) {
        tokens.add(invocation.positionalArguments[1] as Completer<void>);
        return end.future;
      });

      final runs = [notifier.startForegroundBackup('user-1'), notifier.startForegroundBackup('user-1')];
      await pumpEventQueue();
      expect(tokens.single.isCompleted, isFalse);
      end.complete(true);
      await Future.wait(runs);

      await notifier.startForegroundBackup('user-1');
      expect(tokens, hasLength(2));
    });

    test('the phone keeps the app alive from the start to the end of a run', () async {
      final phone = MockPhone();
      when(
        () => phone.backupBegan(
          isAsked: any(named: 'isAsked'),
          left: any(named: 'left'),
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
      when(phone.isCharging).thenAnswer((_) async => false);
      notifier.dispose();
      notifier = BackupNotifier(foregroundUploadService, backgroundUploadService, UploadSpeedManager(), phone: phone);
      expect(notifier.mayHaveMore, isTrue, reason: 'nothing was looked at yet');

      mockCounts(total: 25, remainder: 12);
      final end = Completer<bool>();
      late UploadCallbacks callbacks;
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          isAsked: any(named: 'isAsked'),
          callbacks: any(named: 'callbacks'),
        ),
      ).thenAnswer((call) {
        callbacks = call.namedArguments[#callbacks] as UploadCallbacks;
        return end.future;
      });
      final run = notifier.startForegroundBackup('user-1', isAsked: true);
      await pumpEventQueue();
      verify(() => phone.backupBegan(isAsked: true, left: 12)).called(1);
      callbacks.onSuccess?.call('asset-1', 'remote-1');
      verify(() => phone.backupProgress(any(), done: 1, total: 12)).called(1);
      verifyNever(phone.backupEnded);

      end.complete(true);
      await run;
      verify(phone.backupEnded).called(1);
      expect(notifier.mayHaveMore, isFalse);
    });

    test('a late success after dispose does not throw', () async {
      mockCounts(total: 2, remainder: 2);
      final onSuccess = await startAndCaptureOnSuccess();
      notifier.dispose();

      onSuccess('asset-1', 'remote-1');
    });
  });
}
