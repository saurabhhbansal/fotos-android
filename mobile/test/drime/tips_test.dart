import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/tips.dart';
import 'package:immich_mobile/widgets/settings/tips_page.dart';

import '../unit/presentation/presentation_context.dart';

const _channel = MethodChannel('fotos/tips');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PresentationContext context;
  final asked = <MethodCall>[];
  Object? Function(MethodCall call) answer = (_) => null;

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// What Google Play tells later, on its own
  Future<void> tell(String what) =>
      messenger.handlePlatformMessage(_channel.name, _channel.codec.encodeMethodCall(MethodCall('tip', what)), (_) {});

  Object? shop(MethodCall call) => switch (call.method) {
    'load' => [
      {'id': 'tip_large', 'name': 'Large Tip', 'price': '4,99 €', 'micros': 4990000},
      {'id': 'tip_small', 'name': 'Small Tip', 'price': '0,99 €', 'micros': 990000},
    ],
    _ => null,
  };

  setUp(() async {
    context = await PresentationContext.create();
    asked.clear();
    answer = shop;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      asked.add(call);
      return answer(call);
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_channel, null);
    await context.dispose();
  });

  Future<ProviderContainer> open(WidgetTester tester) async {
    await tester.pumpTestWidget(context, const TipsPage());
    final container = ProviderScope.containerOf(tester.element(find.byType(TipsPage)));
    await container.read(tipsProvider.notifier).load();
    await tester.pump();
    return container;
  }

  testWidgets('tips can be given again and again, one at a time', (tester) async {
    final container = await open(tester);
    expect(
      tester.getTopLeft(find.text('Small Tip')).dy,
      lessThan(tester.getTopLeft(find.text('Large Tip')).dy),
      reason: 'cheapest first',
    );

    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('0,99 €'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.text('Large Tip'));
      await tester.pump();
      await tell('thanks');
      await tester.pump();
      expect(container.read(tipsProvider), (
        products: container.read(tipsProvider).products,
        buying: null,
        message: TipMessage.thanks,
      ));
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    }
    expect(asked.where((call) => call.method == 'buy').map((call) => call.arguments), ['tip_small', 'tip_small']);
  });

  testWidgets('a tip that waits, was called off or did not work', (tester) async {
    final container = await open(tester);
    await tester.tap(find.text('Small Tip'));
    await tell('waiting');
    await tester.pump();
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);

    await tester.tap(find.text('Small Tip'));
    await tell('cancelled');
    await tester.pump();
    expect(container.read(tipsProvider).message, isNull);
    expect(container.read(tipsProvider).buying, isNull);

    answer = (_) => throw PlatformException(code: '3');
    await tester.tap(find.text('Small Tip'));
    await tester.pump();
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
  });

  testWidgets('without Google Play there is nothing to buy and no error', (tester) async {
    answer = (_) => throw PlatformException(code: '3');
    final container = await open(tester);
    expect(container.read(tipsProvider).products, isEmpty);
  });
}
