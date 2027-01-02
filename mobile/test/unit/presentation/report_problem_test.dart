import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/pages/common/report_problem.page.dart';
import 'package:immich_mobile/services/crash_ask.service.dart';
import 'package:immich_mobile/services/report_sender.dart';
import 'package:immich_mobile/utils/report_rules.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'presentation_context.dart';

void main() {
  late PresentationContext context;
  final sent = <ReportRequest>[];
  ReportFailure? failure;

  setUp(() async {
    context = await PresentationContext.create();
    PackageInfo.setMockInitialValues(
      appName: 'Fotos',
      packageName: 'dev.saurabhbansal.fotos',
      version: '1.0',
      buildNumber: '3',
      buildSignature: '',
    );
    sent.clear();
    failure = null;
  });
  tearDown(() async {
    CrashAsk.due.value = null;
    await Store.delete(StoreKey.reportAskedAt);
    await Store.delete(StoreKey.reportAfterCrash);
    await context.dispose();
  });

  Future<void> show(WidgetTester tester, {String? crash, Future<String> Function()? write}) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await tester.pumpTestWidget(
      context,
      ReportProblemPage(
        crash: crash,
        write: write ?? () async => '== Log\nline',
        send: (report) async {
          if (failure case final failure?) {
            throw failure;
          }
          sent.add(report);
        },
      ),
    );
    await tester.pumpAndSettle();
  }

  TextButton send(WidgetTester tester) => tester.widget<TextButton>(find.widgetWithText(TextButton, 'Send'));

  testWidgets('a problem is sent once something is written and Send is tapped', (tester) async {
    await show(tester);
    expect(send(tester).onPressed, isNull);
    expect(sent, isEmpty);

    await tester.enterText(find.byType(TextField).first, 'Albums are empty');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    expect(sent.single.kind, ReportKind.problem);
    expect(sent.single.title, 'Albums are empty');
    expect(sent.single.app, '1.0 (3)');
    expect(sent.single.report, '== Log\nline');
    expect(find.text('Report sent'), findsOneWidget);
  });

  testWidgets('a crash can be reported without words, and what goes along can be read', (tester) async {
    await show(tester, crash: 'crashed in native code');
    expect(find.text('Fotos closed unexpectedly'), findsOneWidget);

    await tester.tap(find.text('See what’s sent'));
    await tester.pumpAndSettle();
    expect(find.text('== Log'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(sent.single.kind, ReportKind.crash);
    expect(sent.single.title, 'crashed in native code');
  });

  testWidgets('a report that did not go can be shared or sent again', (tester) async {
    failure = ReportFailure.offline;
    await show(tester, crash: 'crashed');
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    expect(find.textContaining('could not be sent'), findsOneWidget);
    expect(find.text('Share it instead'), findsOneWidget);
    expect(send(tester).onPressed, isNotNull);
  });

  testWidgets('a report can still be sent when the log cannot be read', (tester) async {
    await show(tester, write: () async => throw StateError('broken'));
    await tester.enterText(find.byType(TextField).first, 'It does not start');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    expect(sent.single.note, 'It does not start');
    expect(sent.single.report, 'The log could not be read (StateError).');
  });

  test('a new crash is asked about once, and not after the person said no', () async {
    await CrashAsk.crashed(DateTime.now(), 'crashed');
    expect(CrashAsk.due.value, 'crashed');

    await CrashAsk.asked();
    await CrashAsk.crashed(DateTime.now(), 'crashed');
    expect(CrashAsk.due.value, isNull);

    await Store.delete(StoreKey.reportAskedAt);
    await Store.put(StoreKey.reportAfterCrash, false);
    await CrashAsk.crashed(DateTime.now(), 'crashed');
    expect(CrashAsk.due.value, isNull);
  });
}
