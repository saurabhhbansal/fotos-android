import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_page.widget.dart';

void main() {
  late bool sharp;

  Future<void> show(WidgetTester tester, {bool isCurrent = true, bool isZoomed = false, bool always = true}) =>
      tester.pumpWidget(
        SharpWhenAtRest(
          isCurrent: isCurrent,
          isZoomed: isZoomed,
          always: always,
          builder: (isSharp) {
            sharp = isSharp;
            return const SizedBox();
          },
        ),
      );

  testWidgets('a photo gets sharp once it rests on the screen', (tester) async {
    await show(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(sharp, isFalse);
    await tester.pump(const Duration(milliseconds: 150));
    expect(sharp, isTrue);
  });

  testWidgets('a photo that is swiped past stays as it is', (tester) async {
    await show(tester);
    await tester.pump(const Duration(milliseconds: 200));
    await show(tester, isCurrent: false);
    await tester.pump(const Duration(seconds: 1));
    expect(sharp, isFalse);
  });

  testWidgets('switched off, only zooming in makes it sharp, and it stays so until the next photo', (tester) async {
    await show(tester, always: false);
    await tester.pump(const Duration(seconds: 1));
    expect(sharp, isFalse);
    await show(tester, always: false, isZoomed: true);
    expect(sharp, isTrue);
    await show(tester, always: false);
    expect(sharp, isTrue);
    await show(tester, always: false, isCurrent: false);
    expect(sharp, isFalse);
  });

  testWidgets('zooming in does not wait', (tester) async {
    await show(tester);
    await show(tester, isZoomed: true);
    expect(sharp, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(sharp, isTrue);
  });
}
