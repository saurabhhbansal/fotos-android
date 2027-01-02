import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/crash_ask.service.dart';
import 'package:immich_mobile/widgets/common/ask_about_crash.dart';

void main() {
  final asked = <String>[];

  Future<NavigatorState> pumpPage(WidgetTester tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: AskAboutCrash(
          ask: (_, crash) {
            asked.add(crash);
            CrashAsk.due.value = null;
          },
          child: const Scaffold(),
        ),
      ),
    );
    return navigator.currentState!;
  }

  setUp(() {
    asked.clear();
    CrashAsk.due.value = null;
  });

  testWidgets('asks at once, also when the crash is known only after the page is up', (tester) async {
    CrashAsk.due.value = 'before';
    await pumpPage(tester);
    await tester.pump();
    expect(asked, ['before']);

    CrashAsk.due.value = 'after';
    expect(asked, ['before', 'after']);
  });

  testWidgets('waits while another page is open over it', (tester) async {
    final navigator = await pumpPage(tester);
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())).ignore();
    await tester.pumpAndSettle();

    CrashAsk.due.value = 'crash';
    expect(asked, isEmpty);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(asked, ['crash']);
  });
}
