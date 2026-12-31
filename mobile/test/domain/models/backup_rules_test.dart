import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_rules.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';

import '../../fixtures/asset.stub.dart';

void main() {
  test('tried again later and later, after a lost connection at once', () {
    expect(BackupRules.retryDelay(.network, 9), Duration.zero);
    expect(
      [for (var i = 1; i <= 7; i++) BackupRules.retryDelay(.other, i).inSeconds],
      [900, 3600, 14400, 57600, 86400, 86400, 86400],
    );
    expect(BackupRules.retryDelay(.file, 1 << 40).inSeconds, 86400);
  });

  test('due', () {
    final now = DateTime(2026, 12, 30);
    BackupIssue issue(BackupIssueKind kind, int attempts, Duration ago) =>
        BackupIssue(kind: kind, reason: 'r', attempts: attempts, last: now.subtract(ago));
    expect(issue(.other, 1, const Duration(seconds: 899)).isDue(now), isFalse);
    expect(issue(.other, 1, const Duration(seconds: 900)).isDue(now), isTrue);
    expect(issue(.network, 5, Duration.zero).isDue(now), isTrue);
  });

  test('a run ends when the rest would fail in the same way', () {
    expect(BackupRules.endsRun(.server, inARow: 3), isFalse);
    expect(BackupRules.endsRun(.server, inARow: 4), isTrue);
    expect(BackupRules.endsRun(.file, inARow: 99), isFalse);
  });

  test('while the time may end at any moment, photos go first and long videos last', () {
    LocalAsset asset(String id, [int seconds = 0]) => LocalAssetStub.image1.copyWith(
      id: id,
      type: seconds > 0 ? AssetType.video : AssetType.image,
      durationMs: seconds * 1000,
    );
    final mixed = [asset('long', 900), asset('p1'), asset('short', 12), asset('p2'), asset('mid', 45), asset('s2', 12)];
    expect(BackupRules.forShortTime(mixed).map((a) => a.id), ['p1', 'p2', 'short', 's2', 'mid', 'long']);
  });

  test('what follows a run in the background', () {
    expect(BackupRules.afterRun(isFinished: true, isTimeUp: true, sent: 0), BackgroundRun.done);
    expect(BackupRules.afterRun(isFinished: false, isTimeUp: true, sent: 3), BackgroundRun.more);
    expect(BackupRules.afterRun(isFinished: false, isTimeUp: true, sent: 0), BackgroundRun.retry);
    expect(BackupRules.afterRun(isFinished: false, isTimeUp: false, sent: 3), BackgroundRun.retry);
  });

  test('what stands in the way', () {
    BackupIssueKind file(int code) => BackupRules.kindOf(error: FileSystemException('', '', OSError('', code)));
    expect(file(28), BackupIssueKind.phoneStorage);
    expect(file(2), BackupIssueKind.file);
    expect(BackupRules.kindOf(error: TimeoutException('')), BackupIssueKind.network);
    expect(
      [
        for (final status in [0, 429, 503, 413, 422, 460, 403, null]) BackupRules.kindOf(status: status),
      ],
      <BackupIssueKind>[.network, .server, .server, .file, .file, .phoneStorage, .other, .other],
    );
  });
}
