import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/widgets/settings/people_settings.dart';

import '../unit/presentation/presentation_context.dart';

class _Drime extends DrimeService {
  final asked = <String>[];
  bool? isAllowed = true;
  bool isAnyoneKnown = true;
  bool isPossible = true;
  bool isKept = false;
  bool isThere = false;

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<PeopleState> peopleCopy([String action = 'state', bool isKept = false]) async {
    switch (action) {
      case 'state':
        break;
      case 'allow' || 'refuse' || 'forget':
        asked.add(isKept ? '$action and keep' : action);
        isAllowed = action == 'allow';
        this.isKept = isKept;
        isAnyoneKnown = isAnyoneKnown && action != 'forget';
      default:
        asked.add(action);
        this.isKept = action == 'keep';
        isThere = action != 'erase';
    }
    return (
      isAllowed: isAllowed,
      canFind: true,
      isAnyoneKnown: isAnyoneKnown,
      isPossible: isPossible,
      isKept: this.isKept,
      isErasing: false,
      isThere: isThere,
      isOlderThere: false,
    );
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

  final copySwitch = find.descendant(
    of: find.widgetWithText(SwitchListTile, 'Keep people in Drime'),
    matching: find.byType(Switch),
  );
  final findSwitch = find.descendant(
    of: find.widgetWithText(SwitchListTile, 'Group people'),
    matching: find.byType(Switch),
  );
  bool isOn(WidgetTester tester) => tester.widget<Switch>(copySwitch).value;

  testWidgets('nobody is looked for before a yes, and a no leaves the choice what happens with those found', (
    tester,
  ) async {
    drime
      ..isAllowed = null
      ..isAnyoneKnown = false;
    await show(tester);
    expect(copySwitch, findsNothing);
    await tester.tap(findSwitch);
    await tester.pumpAndSettle();
    expect(find.text('Group people in your photos?'), findsOneWidget);
    expect(drime.asked, isEmpty);
    // the copy in Drime is a choice of its own, and off
    expect(isOn(tester), false);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(drime.asked, ['refuse']);
    drime.isAnyoneKnown = true;
    expect(tester.widget<Switch>(findSwitch).value, false);

    await tester.tap(findSwitch);
    await tester.pumpAndSettle();
    await tester.ensureVisible(copySwitch);
    await tester.tap(copySwitch);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Group people'));
    await tester.pumpAndSettle();
    expect(drime.asked, ['refuse', 'allow and keep']);
    expect(isOn(tester), true);

    await tester.tap(findSwitch);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turn off, keep people'));
    await tester.pumpAndSettle();
    expect(drime.asked.last, 'refuse');
    await tester.tap(find.text('Delete people…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(drime.asked.last, 'forget');
    expect(find.text('Delete people…'), findsNothing);
    expect(tester.takeException(), null);
  });

  testWidgets('people go to Drime only after a yes, and turning it off asks about the copy', (tester) async {
    await show(tester);
    expect(isOn(tester), false);
    expect(find.text('Delete the copy in Drime'), findsNothing);
    await tester.tap(copySwitch);
    await tester.pumpAndSettle();
    expect(isOn(tester), true);
    expect(drime.asked, ['keep']);

    await tester.tap(copySwitch);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(isOn(tester), true);
    expect(drime.asked, ['keep']);

    await tester.tap(copySwitch);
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
    await tester.tap(copySwitch);
    await tester.pumpAndSettle();
    expect(drime.asked, isEmpty);
    expect(find.text('This phone does not write to Drime.'), findsOneWidget);
  });
}
