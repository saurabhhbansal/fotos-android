import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/services/backup_notices.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<BackupNoticeKind> told;
  late DateTime now;
  late BackupNotices notices;

  setUpAll(() async {
    final db = Drift(NativeDatabase.memory());
    await StoreService.init(storeRepository: StoreRepository(db));
    await SettingsRepository.ensureInitialized(db);
  });

  setUp(() async {
    await SettingsRepository.instance.write(.backupNotify, true);
    now = DateTime(2026, 12, 1);
    told = [];
    notices = BackupNotices(show: (kind, _, _) async => told.add(kind), now: () => now);
    await notices.opened();
  });

  test('a finished backup is told once 10 photos were sent, also in several runs', () async {
    await notices.afterRun(sent: 6, left: 5, isFinished: false);
    expect(told, isEmpty);
    await notices.afterRun(sent: 5, left: 0, isFinished: true);
    expect(told, [BackupNoticeKind.finished]);
    await notices.afterRun(sent: 0, left: 0, isFinished: true);
    expect(told, hasLength(1));
  });

  test('a full Drime is told at most once a day', () async {
    await notices.afterRun(sent: 0, left: 20, isFinished: true, full: 'full');
    now = now.add(const Duration(hours: 20));
    await notices.opened();
    await notices.afterRun(sent: 0, left: 20, isFinished: true, full: 'full');
    expect(told, [BackupNoticeKind.stopped]);
    now = now.add(const Duration(hours: 5));
    await notices.afterRun(sent: 0, left: 20, isFinished: true, full: 'full');
    expect(told, hasLength(2));
  });

  test('photos that wait are told after two days, once', () async {
    now = now.add(const Duration(days: 1));
    await notices.afterRun(sent: 0, left: 20, isFinished: false);
    expect(told, isEmpty);
    now = now.add(const Duration(days: 2));
    await notices.afterRun(sent: 0, left: 9, isFinished: false);
    expect(told, isEmpty);
    await notices.afterRun(sent: 0, left: 20, isFinished: false);
    await notices.afterRun(sent: 0, left: 20, isFinished: false);
    expect(told, [BackupNoticeKind.waiting]);
  });

  test('nothing is told while the switch is off', () async {
    await SettingsRepository.instance.write(.backupNotify, false);
    await notices.afterRun(sent: 50, left: 0, isFinished: true);
    expect(told, isEmpty);
  });
}
