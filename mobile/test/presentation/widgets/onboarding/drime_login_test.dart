import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/drime/drime_login.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/phone_upkeep.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_handler.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_handler_stub.dart';
import 'package:immich_mobile/services/share_inbox.dart';
import 'package:immich_mobile/utils/upload_speed_calculator.dart';
import 'package:mocktail/mocktail.dart';

import '../../../service.mocks.dart';
import '../../../widget_tester_extensions.dart';

class _Drime extends Fake implements DrimeService {
  /// Answers a moment later, as Drime does: the page has shown that it is busy by then
  @override
  Future<Map<String, dynamic>> call(String path, [Map<String, Object?> body = const {}]) =>
      Future.delayed(const Duration(milliseconds: 300), () => {'isSame': true});
}

class _Reconnect extends ReconnectNotifier {
  @override
  bool build() => true;

  @override
  Future<void> refresh() async {}
}

class _NothingWaiting extends ShareInboxSender {
  @override
  int build() => 0;
}

class _Upkeep extends Mock implements PhoneUpkeep {}

void main() {
  late Drift db;

  setUpAll(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db), listenUpdates: false);
  });

  tearDownAll(() => db.close());

  testWidgets('goes back to the page it came from once signed in', (tester) async {
    DrimeService.instance = _Drime();
    final sync = MockBackgroundSyncManager();
    when(sync.syncRemote).thenAnswer((_) async => false);
    when(sync.hashAssets).thenAnswer((_) async {});
    final upkeep = _Upkeep();
    when(upkeep.run).thenAnswer((_) async {});

    await tester.pumpConsumerWidget(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: DrimeLogin(isReconnect: true)))),
          child: const Text('open'),
        ),
      ),
      overrides: [
        reconnectProvider.overrideWith(_Reconnect.new),
        waitingSharesProvider.overrideWith(_NothingWaiting.new),
        backgroundSyncProvider.overrideWithValue(sync),
        viewIntentHandlerProvider.overrideWithValue(const StubViewIntentHandler()),
        phoneUpkeepProvider.overrideWithValue(upkeep),
        syncAlbumsProvider.overrideWithValue(() async {}),
        backupProvider.overrideWith(
          (_) => BackupNotifier(MockForegroundUploadService(), MockBackgroundUploadService(), UploadSpeedManager()),
        ),
      ],
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use an access token'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'token');
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.byType(DrimeLogin), findsNothing);
  });
}
