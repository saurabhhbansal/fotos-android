import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/cloud_provider.model.dart';
import 'package:immich_mobile/presentation/widgets/cloud/cloud_list.widget.dart';

import '../../../widget_tester_extensions.dart';

void main() {
  Future<List<CloudProvider>> pumpList(WidgetTester tester, {String? account, bool needsSignIn = false}) async {
    final opened = <CloudProvider>[];
    await tester.pumpConsumerWidget(
      SingleChildScrollView(
        child: CloudList(account: account, needsSignIn: needsSignIn, onOpen: opened.add),
      ),
    );
    return opened;
  }

  testWidgets('only Drime can be connected, the others are shown as not there yet', (tester) async {
    final opened = await pumpList(tester);

    for (final name in ['Drime', 'pCloud', 'Koofr', 'OneDrive', 'Dropbox', 'Google Drive', 'USB drive']) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text('Tap to connect'), findsOneWidget);
    expect(find.text('Not available yet'), findsNWidgets(CloudProvider.values.length - 1));
    expect(find.byType(CloudLogo), findsNWidgets(CloudProvider.values.length));

    await tester.tap(find.text('pCloud'));
    await tester.tap(find.text('Drime'));

    expect(opened, [CloudProvider.drime]);
  });

  testWidgets('a connected Drime shows whose it is', (tester) async {
    await pumpList(tester, account: 'someone@example.com');

    expect(find.text('someone@example.com'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
  });

  testWidgets('a sign-in that has ended says so', (tester) async {
    await pumpList(tester, account: 'someone@example.com', needsSignIn: true);

    expect(find.text('Sign in again'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsNothing);
  });

  test('a build for a store lists only what works', () {
    expect(CloudProvider.listed(isStoreBuild: true), [CloudProvider.drime]);
    expect(CloudProvider.listed(isStoreBuild: false), CloudProvider.values);
  });

  testWidgets('every logo is there to load', (tester) async {
    for (final provider in CloudProvider.values) {
      if (provider.logo case final logo?) {
        final bytes = await tester.runAsync(() => DefaultAssetBundle.of(tester.binding.rootElement!).load(logo));
        expect(bytes!.lengthInBytes, greaterThan(0), reason: logo);
      }
    }
  });
}
