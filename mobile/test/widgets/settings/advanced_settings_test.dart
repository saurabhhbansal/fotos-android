import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/providers/infrastructure/sync.provider.dart';
import 'package:immich_mobile/providers/test_version.provider.dart';
import 'package:immich_mobile/widgets/settings/advanced_settings.dart';
import 'package:mocktail/mocktail.dart';

import '../../unit/presentation/presentation_context.dart';

class _LocalSync extends Mock implements LocalSyncService {}

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() => context.dispose());

  final readAgain = find.text('Read the library again');
  final troubleshooting = find.text('Troubleshooting');
  final logLevel = find.textContaining('Log level');

  testWidgets('only a version that is still tried out has the tools that look inside', (tester) async {
    for (final isTestVersion in [true, false]) {
      await tester.pumpTestWidget(
        context,
        AdvancedSettings(key: ValueKey(isTestVersion)),
        overrides: [isTestVersionProvider.overrideWith((_) async => isTestVersion)],
      );

      expect(troubleshooting, isTestVersion ? findsOneWidget : findsNothing);
      expect(logLevel, isTestVersion ? findsOneWidget : findsNothing);
      expect(readAgain, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('reading the library again does what the three sync jobs did', (tester) async {
    final localSync = _LocalSync();
    final sync = context.service.backgroundSync;
    when(localSync.resetFullSync).thenAnswer((_) async {});
    when(() => sync.syncLocal(full: true)).thenAnswer((_) async => true);
    when(sync.hashAssets).thenAnswer((_) async {});
    when(sync.syncRemote).thenAnswer((_) async => true);
    await tester.pumpTestWidget(
      context,
      const AdvancedSettings(),
      overrides: [
        isTestVersionProvider.overrideWith((_) async => false),
        localSyncServiceProvider.overrideWithValue(localSync),
      ],
    );

    await tester.tap(readAgain);
    await tester.pumpAndSettle();

    verifyInOrder([localSync.resetFullSync, () => sync.syncLocal(full: true), sync.hashAssets, sync.syncRemote]);
    expect(find.text('The library was read again'), findsOneWidget);
  });
}
