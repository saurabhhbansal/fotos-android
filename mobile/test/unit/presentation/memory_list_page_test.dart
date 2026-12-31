import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/presentation/pages/memory_list.page.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:intl/intl.dart';

import '../factories/remote_asset_factory.dart';
import 'presentation_context.dart';

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() async => await context.dispose());

  Memory newMemory({
    required MemoryKind type,
    required DateTime memoryAt,
    String? personName,
    bool isFavorite = false,
  }) {
    final assets = [for (var i = 0; i < 1; i++) RemoteAssetFactory.create()];
    return Memory(
      id: 'memory-${memoryAt.toIso8601String()}',
      kind: type,
      year: memoryAt.year,
      name: personName,
      date: memoryAt,
      isFavorite: isFavorite,
      assets: assets,
      cover: assets.first,
    );
  }

  Future<void> pumpPage(WidgetTester tester, List<Memory> memories) => tester.pumpTestWidget(
    context,
    const MemoryListPage(),
    overrides: [memoriesProvider.overrideWith((ref) => memories)],
    expectSettle: false,
  );

  group('MemoryListPage', () {
    testWidgets('shows the date of each on this day memory', (tester) async {
      await pumpPage(tester, [
        newMemory(type: MemoryKind.onThisDay, memoryAt: DateTime(2025, 10, 7)),
        newMemory(type: MemoryKind.onThisDay, memoryAt: DateTime(2025, 10, 6)),
      ]);
      await tester.pump();

      expect(find.text('October 7, 2025'), findsOneWidget);
      expect(find.text('October 6, 2025'), findsOneWidget);
      expect(find.textContaining('ago'), findsNothing);
    });

    testWidgets('shows the date when intl has no date formats for the app language', (tester) async {
      Intl.defaultLocale = 'kab';
      addTearDown(() => Intl.defaultLocale = null);
      await pumpPage(tester, [newMemory(type: MemoryKind.onThisDay, memoryAt: DateTime(2025, 10, 7))]);
      await tester.pump();

      expect(find.text('October 7, 2025'), findsOneWidget);
    });

    testWidgets('the heart shows the favorites', (tester) async {
      await pumpPage(tester, [
        newMemory(type: MemoryKind.bestOf, memoryAt: DateTime(2025), isFavorite: true),
        newMemory(type: MemoryKind.bestOf, memoryAt: DateTime(2024)),
      ]);
      await tester.pump();
      expect(find.text('Best of 2024'), findsOneWidget);
      await tester.tap(find.byTooltip('Favorites'));
      await tester.pump();
      expect(find.text('Best of 2024'), findsNothing);
      expect(find.text('Best of 2025'), findsOneWidget);
    });

    testWidgets('shows the person name for a birthday memory', (tester) async {
      await pumpPage(tester, [
        newMemory(type: MemoryKind.birthday, memoryAt: DateTime(2025, 10, 7), personName: 'Alice'),
      ]);
      await tester.pump();

      expect(find.text("Alice's birthday"), findsOneWidget);
      expect(find.text('October 7, 2025'), findsNothing);
    });
  });
}
