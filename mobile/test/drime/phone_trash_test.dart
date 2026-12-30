import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/widgets/settings/agent_request.page.dart';
import 'package:immich_mobile/widgets/settings/free_up_space_settings.dart';
import 'package:mocktail/mocktail.dart';

import '../unit/presentation/presentation_context.dart';

/// Android before version 11 has no trash for photos: what Free Up Space removes would have no way back (#63).
void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() => context.dispose());

  Future<void> show(WidgetTester tester, int sdk, Widget page) async {
    when(() => context.service.cleanup.service.getDefaultKeepAlbumIds(any())).thenReturn(const {});
    when(context.repository.permission.getAndroidSdkVersion).thenAnswer((_) async => sdk);
    await tester.pumpTestWidget(
      context,
      page,
      overrides: [localAlbumProvider.overrideWith((_) => Stream.value(const []))],
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (final (sdk, isOff) in [(28, true), (29, true), (30, false), (36, false)]) {
    testWidgets('Android API $sdk: Free Up Space is ${isOff ? 'off' : 'there'}', (tester) async {
      await show(tester, sdk, const Scaffold(body: FreeUpSpaceSettings()));
      expect(find.text(StaticTranslations.instance.free_up_space_no_trash), isOff ? findsOneWidget : findsNothing);
      expect(find.byType(Stepper), isOff ? findsNothing : findsOneWidget);
    });

    testWidgets('Android API $sdk: an assistant’s proposal can${isOff ? 'not' : ''} be confirmed', (tester) async {
      const request = {
        'id': 'chg_1#0',
        'kind': 'free_up',
        'items': ['p1'],
        'client': 'Claude',
        'received': 0,
      };
      await show(tester, sdk, const AgentRequestPage(request: request));
      expect(find.text(StaticTranslations.instance.free_up_space_no_trash), isOff ? findsOneWidget : findsNothing);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isOff ? isNull : isNotNull);
    });
  }
}
