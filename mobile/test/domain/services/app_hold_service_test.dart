import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/app_hold.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../service.mocks.dart';

void main() {
  late MockBackgroundWorkerFgService phone;
  late AppHold hold;
  final stopped = <HoldUser>[];

  setUp(() {
    phone = MockBackgroundWorkerFgService();
    when(
      () => phone.backupBegan(
        isAsked: any(named: 'isAsked'),
        left: any(named: 'left'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => phone.restoreBegan(
        title: any(named: 'title'),
        stopLabel: any(named: 'stopLabel'),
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
    hold = AppHold(phone);
    stopped.clear();
  });

  Future<void> backup() => hold.begin(HoldUser.backup, isAsked: true, left: 20, onStop: () => stopped.add(.backup));

  Future<void> restore() =>
      hold.begin(HoldUser.restore, title: 'Restoring', stopLabel: 'Pause', onStop: () => stopped.add(.restore));

  test('a restore counts before a backup, which has the notification again after it', () async {
    await backup();
    await restore();
    await hold.progress(HoldUser.backup, '1 of 20', done: 1, total: 20);
    hold.onStop();
    await hold.end(HoldUser.restore);
    hold.onStop();
    await hold.end(HoldUser.backup);

    expect(stopped, [HoldUser.restore, HoldUser.backup]);
    verifyInOrder([
      () => phone.backupBegan(isAsked: true, left: 20),
      () => phone.restoreBegan(title: 'Restoring', stopLabel: 'Pause'),
      () => phone.backupBegan(isAsked: true, left: 20),
      () => phone.backupProgress('1 of 20', done: 1, total: 20),
      phone.backupEnded,
    ]);
    // only that once: not while the restore was shown
    verifyNever(() => phone.backupProgress('1 of 20', done: 1, total: 20));
  });

  test('a backup that ends while originals come back does not let go of the app', () async {
    await restore();
    await backup();
    await hold.end(HoldUser.backup);

    verifyNever(phone.backupEnded);
    verifyNever(
      () => phone.backupBegan(
        isAsked: any(named: 'isAsked'),
        left: any(named: 'left'),
      ),
    );
    await hold.end(HoldUser.restore);
    verify(phone.backupEnded).called(1);
  });
}
