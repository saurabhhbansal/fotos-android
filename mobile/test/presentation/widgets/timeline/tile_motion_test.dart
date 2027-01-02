import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/presentation/widgets/timeline/tile_motion.widget.dart';

void main() {
  late TileMotion motion;
  const grid = 'library';

  setUp(() => motion = TileMotion());

  Future<void> show(WidgetTester tester, List<String> photos) {
    motion.saw(grid, photos.length);
    return tester.pumpWidget(
      MaterialApp(
        home: ListView(
          children: [
            for (final photo in photos)
              // (the key is the place, as in the timeline: a photo that moves gets a new tile)
              KeyedSubtree(
                key: ValueKey((photos.indexOf(photo), photo)),
                child: SizedBox(
                  height: 100,
                  child: MovingTile(motion: motion, tag: photo, child: Text(photo)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  RenderMovingTile tile(WidgetTester tester, String photo) =>
      tester.renderObject(
            find.byWidgetPredicate((widget) => widget is MovingTile && widget.tag == photo, skipOffstage: false),
          )
          as RenderMovingTile;

  testWidgets('what stays slides into the gap of what went', (tester) async {
    await show(tester, ['a', 'b', 'c']);

    await show(tester, ['b', 'c']);

    expect(tile(tester, 'b').shift, const Offset(0, 100), reason: 'painted where it was');
    await tester.pump();
    await tester.pump(TileMotion.duration ~/ 2);
    expect(tile(tester, 'b').shift.dy, inExclusiveRange(0, 100));
    await tester.pumpAndSettle();
    expect([tile(tester, 'b').shift, tile(tester, 'c').shift], [Offset.zero, Offset.zero]);
    motion.dispose();
  });

  testWidgets('what comes makes room', (tester) async {
    await show(tester, ['b']);

    await show(tester, ['a', 'b']);

    expect(tile(tester, 'b').shift, const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(tile(tester, 'b').shift, Offset.zero);
    motion.dispose();
  });

  testWidgets('another grid is simply shown', (tester) async {
    await show(tester, ['a', 'b']);

    motion.saw('favorites', 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ListView(
          children: [
            SizedBox(
              height: 100,
              child: MovingTile(motion: motion, tag: 'b', child: const Text('b')),
            ),
          ],
        ),
      ),
    );

    expect(motion.isSettling, false);
    expect(tile(tester, 'b').shift, Offset.zero);
    motion.dispose();
  });

  testWidgets('a change too large to follow is simply shown', (tester) async {
    motion.saw(grid, 10);

    motion.saw(grid, 10 + TileMotion.most + 1);

    expect(motion.isSettling, false);
    motion.dispose();
  });
}
