import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/picture_text.model.dart';
import 'package:immich_mobile/domain/utils/text_links.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/ocr_overlay.widget.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/text_link_sheet.widget.dart';

import '../../../widget_tester_extensions.dart';

PictureMark _mark(String text, double top, {double bottom = 0, double left = 0.1, double right = 0.9}) {
  final low = bottom == 0 ? top + 0.05 : bottom;
  return (text: text, corners: [Offset(left, top), Offset(right, top), Offset(right, low), Offset(left, low)]);
}

void main() {
  const picture = Rect.fromLTWH(0, 100, 800, 400);
  final text = PictureText(
    lines: [_mark('First line', 0.1), _mark('see example.com', 0.3), _mark('Third line', 0.5)],
    codes: [_mark('https://shop.example/x', 0.6, bottom: 0.9, left: 0.4, right: 0.6)],
  );
  late List<String> copied;
  late int belowTaps;
  late double belowMoved;

  Future<void> show(WidgetTester tester) async {
    copied = [];
    belowTaps = 0;
    belowMoved = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpConsumerWidget(
      Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => belowTaps++,
            onVerticalDragUpdate: (details) => belowMoved += details.delta.dy,
          ),
          PictureTextLayer(text: text, picture: picture),
        ],
      ),
    );
    await tester.pump();
  }

  Offset at(double x, double y) => picture.topLeft + Offset(x * picture.width, y * picture.height);

  testWidgets('text is marked over several lines and copied line by line', (tester) async {
    await show(tester);
    final finger = await tester.startGesture(at(0.12, 0.125));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await finger.moveTo(at(0.5, 0.3));
    await tester.pump();
    await finger.moveTo(at(0.88, 0.525));
    await tester.pump();
    await finger.up();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(copied, ['First line\nsee example.com\nThird line']);
  });

  testWidgets('an address opens nothing by itself: all of it is shown first', (tester) async {
    await show(tester);
    // (the address is the right part of the line)
    await tester.tapAt(at(0.7, 0.325));
    await tester.pumpAndSettle();
    expect(find.byType(TextLinkSheet), findsOneWidget);
    expect(find.text('https://example.com'), findsOneWidget);
    expect(belowTaps, 0);
  });

  testWidgets('a code is used by a tap', (tester) async {
    await show(tester);
    await tester.tapAt(at(0.5, 0.75));
    await tester.pumpAndSettle();
    expect(tester.widget<TextLinkSheet>(find.byType(TextLinkSheet)).link.kind, TextLinkKind.web);
    expect(find.text('https://shop.example/x'), findsOneWidget);
    expect(find.text('shop.example'), findsOneWidget);
  });

  testWidgets('the photo below feels touches beside the text and can be moved on it', (tester) async {
    await show(tester);
    await tester.tapAt(at(0.05, 0.95));
    await tester.pump(kDoubleTapTimeout);
    expect(belowTaps, 1);
    await tester.dragFrom(at(0.3, 0.125), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(belowMoved, greaterThan(50));
  });
}
