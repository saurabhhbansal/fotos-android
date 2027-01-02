import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/whats_new.service.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/presentation/pages/onboarding/login.page.dart';
import 'package:immich_mobile/providers/infrastructure/cloud.provider.dart';
import 'package:immich_mobile/providers/whats_new.provider.dart';
import 'package:immich_mobile/services/share_inbox.dart';

import '../../../widget_tester_extensions.dart';

const _list = '''
[{"version": "1.0.0", "name": "Fotos 1.0", "items": [{"icon": "library", "title": "Your Whole Library", "text": "One place."}]}]
''';

class _NothingWaiting extends ShareInboxSender {
  @override
  int build() => 0;
}

void main() {
  String? seen;

  Future<void> pumpPage(WidgetTester tester, {String? account}) => tester.pumpConsumerWidget(
    const LoginPage(),
    overrides: [
      whatsNewServiceProvider.overrideWithValue(
        WhatsNewService(
          version: () async => '1.0.0',
          list: () async => _list,
          read: () => seen,
          write: (shown) async => seen = shown,
        ),
      ),
      cloudAccountProvider.overrideWith((ref) => account),
      reconnectProvider.overrideWith(ReconnectNotifier.new),
      waitingSharesProvider.overrideWith(_NothingWaiting.new),
    ],
  );

  FilledButton next(WidgetTester tester) => tester.widget(find.widgetWithText(FilledButton, 'Next'));

  setUp(() => seen = null);

  testWidgets('somebody new reads what the app does, then chooses a cloud', (tester) async {
    await pumpPage(tester);

    expect(find.text('Welcome to Fotos'), findsOneWidget);
    expect(find.text('Your Whole Library'), findsOneWidget);

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    expect(find.text('Choose your cloud'), findsOneWidget);
    expect(next(tester).onPressed, isNull);
  });

  testWidgets('somebody who has been here goes straight to the clouds', (tester) async {
    seen = '1.0.0';

    await pumpPage(tester);

    expect(find.text('Welcome to Fotos'), findsNothing);
    expect(find.text('Choose your cloud'), findsOneWidget);
  });

  testWidgets('with Drime connected the way on is open', (tester) async {
    seen = '1.0.0';

    await pumpPage(tester, account: 'someone@example.com');

    expect(find.text('someone@example.com'), findsOneWidget);
    expect(next(tester).onPressed, isNotNull);
  });
}
