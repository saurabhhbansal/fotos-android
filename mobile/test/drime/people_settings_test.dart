import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/widgets/settings/people_settings.dart';

import '../unit/presentation/presentation_context.dart';

class _Drime extends DrimeService {
  final asked = <String>[];
  bool isPossible = true;
  bool isKept = false;
  bool isThere = false;

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<({bool isPossible, bool isKept, bool isErasing, bool isThere, bool isOlderThere})> peopleCopy([
    String action = 'state',
  ]) async {
    if (action != 'state') {
      asked.add(action);
      isKept = action == 'keep';
      isThere = action != 'erase';
    }
    return (isPossible: isPossible, isKept: isKept, isErasing: false, isThere: isThere, isOlderThere: false);
  }
}

void main() {
  late PresentationContext context;
  late _Drime drime;

  setUp(() async {
    context = await PresentationContext.create();
    DrimeService.instance = drime = _Drime();
  });
  tearDown(() => context.dispose());

  Future<void> show(WidgetTester tester) async {
    await tester.pumpTestWidget(context, const Scaffold(body: PeopleSettings()));
    await tester.pumpAndSettle();
  }

  bool isOn(WidgetTester tester) => tester.widget<Switch>(find.byType(Switch)).value;

  testWidgets('people go to Drime only after a yes, and turning it off asks about the copy', (tester) async {
    await show(tester);
    expect(isOn(tester), false);
    expect(find.text('Delete the copy in Drime'), findsNothing);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(isOn(tester), true);
    expect(drime.asked, ['keep']);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(isOn(tester), true);
    expect(drime.asked, ['keep']);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep it as it is'));
    await tester.pumpAndSettle();
    expect(isOn(tester), false);
    expect(drime.asked, ['keep', 'stop']);

    // the copy that is still there can be deleted later
    await tester.tap(find.text('Delete the copy in Drime'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete the copy in Drime').last);
    await tester.pumpAndSettle();
    expect(drime.asked, ['keep', 'stop', 'erase']);
    expect(find.text('Delete the copy in Drime'), findsNothing);
    expect(tester.takeException(), null);
  });

  testWidgets('a phone that only looks can’t turn it on', (tester) async {
    drime.isPossible = false;
    await show(tester);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(drime.asked, isEmpty);
    expect(find.text('This phone does not write to Drime.'), findsOneWidget);
  });
}
