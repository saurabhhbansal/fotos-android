import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/privacy_shield.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/presentation/widgets/locked_view.widget.dart';
import 'package:immich_mobile/providers/privacy_shield.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../unit/presentation/presentation_context.dart';

class _Phone extends Mock implements PermissionApi {}

/// An action that somebody started, and that waits for the answer to a question of Android
class _Page extends StatefulWidget {
  const _Page();

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  @override
  Widget build(BuildContext context) =>
      ListView.builder(itemBuilder: (_, at) => SizedBox(height: 50, child: Text('$at')));
}

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() => context.dispose());

  testWidgets('under a question of Android the page is covered, and is as it was afterwards', (tester) async {
    final phone = _Phone();
    when(() => phone.setPrivate(any())).thenAnswer((_) async {});
    await tester.pumpTestWidget(
      context,
      const LockedView(child: _Page()),
      overrides: [privacyShieldProvider.overrideWith((_) => PrivacyShield(phone))],
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -1000));
    await tester.pumpAndSettle();
    final page = tester.state(find.byType(_Page));
    final seen = tester.widget<Text>(find.byType(Text).first).data;
    expect(seen, isNot('0'));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(find.byType(Text), findsNothing, reason: 'nothing of it is drawn');
    expect(page.mounted, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(_Page)), same(page));
    expect(tester.widget<Text>(find.byType(Text).first).data, seen);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
