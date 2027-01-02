import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/utils/scrub.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/scrub_bar.widget.dart';

void main() {
  group('a finger on the time bar', () {
    ScrubInput at(double x) => ScrubInput(touch: Offset(x, 0), width: 400, from: 0.5);

    test('carries the video on from where it is', () {
      final input = at(20)..move(const Offset(60, 0));

      expect((input.fraction, input.speed, input.hasMoved), (0.6, 1.0, true));
    });

    test('moves it ever more finely the further away it is', () {
      for (final (away, speed) in [(0.0, 1.0), (43.0, 1.0), (44.0, 0.5), (88.0, 0.25), (132.0, 0.1), (300.0, 0.1)]) {
        final input = at(100)..move(Offset(140, -away));
        expect(input.speed, speed, reason: '$away');
        expect(input.fraction, closeTo(0.5 + 0.1 * speed, 1e-9), reason: '$away');
      }
    });

    test('stays within the video', () {
      expect((at(0)..move(const Offset(900, 0))).fraction, 1);
      expect((at(0)..move(const Offset(-900, 0))).fraction, 0);
    });

    test('has tapped where it came down if it hardly moved', () {
      final input = at(300)..move(const Offset(303, 8));

      expect((input.hasMoved, input.tapped), (false, 0.75));
    });
  });

  testWidgets('a touch does not make the video jump, a tap and a drag move it', (tester) async {
    final places = <double>[];
    final speeds = <double?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: ScrubBar(value: 0.5, onChanged: places.add, onScrub: speeds.add),
            ),
          ),
        ),
      ),
    );
    final left = tester.getTopLeft(find.byType(ScrubBar)) + const Offset(0, 20);

    final finger = await tester.startGesture(left + const Offset(40, 0));
    await tester.pump(const Duration(seconds: 1));
    expect(places, isEmpty);
    await finger.moveBy(const Offset(40, -60));
    await finger.up();
    expect(places.single, closeTo(0.55, 1e-9));
    expect(speeds, [1, 0.5, null]);

    places.clear();
    await tester.tapAt(left + const Offset(100, 0));
    expect(places.single, closeTo(0.25, 1e-9));
  });
}
