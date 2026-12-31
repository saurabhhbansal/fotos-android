import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/presentation/pages/memory.page.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_card.widget.dart';
import 'package:mocktail/mocktail.dart';
import '../../service.mocks.dart';
import '../factories/remote_asset_factory.dart';
import 'presentation_context.dart';

class _Drime extends Fake implements DrimeService {
  final changes = <Map<String, Object?>>[];

  @override
  Future<void> changeMemory(String action, {String? id, Map<String, Object?> how = const {}}) async =>
      changes.add({'action': action, 'id': id, ...how});
}

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() async => await context.dispose());

  Memory newMemory({required MemoryKind type, required DateTime memoryAt, String? personName}) {
    final assets = [for (var i = 0; i < 3; i++) RemoteAssetFactory.create()];
    return Memory(
      id: 'memory-${memoryAt.toIso8601String()}',
      kind: type,
      year: memoryAt.year,
      name: personName,
      date: memoryAt,
      assets: assets,
      cover: assets.first,
    );
  }

  Future<void> pumpPage(WidgetTester tester, List<Memory> memories) =>
      tester.pumpTestWidget(context, MemoryPage(memories: memories, memoryIndex: 0), expectSettle: false);

  group('MemoryPage', () {
    testWidgets('Ignore repeated clicks during the animation triggered by clicking, '
        'and allow page flipping to continue after the end', (tester) async {
      final Memory memory = newMemory(type: MemoryKind.onThisDay, memoryAt: DateTime(2025, 10, 7));
      final MockAssetService assetService = context.service.asset.service;
      when(() => assetService.watchAsset(memory.assets[0])).thenAnswer((_) => const Stream<BaseAsset?>.empty());
      when(() => assetService.watchAsset(memory.assets[1])).thenAnswer((_) => const Stream<BaseAsset?>.empty());
      when(() => assetService.watchAsset(memory.assets[2])).thenAnswer((_) => const Stream<BaseAsset?>.empty());

      await pumpPage(tester, [memory]);

      await tester.pump();
      await tester.tapAt(const Offset(760.0, 500.0));
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 200));
      await tester.tapAt(const Offset(760.0, 500.0));
      await tester.pumpAndSettle();

      final finder = find.byWidgetPredicate(
        (widget) => widget is PageView && widget.scrollDirection == Axis.horizontal,
      );

      final pageView = tester.widget<PageView>(finder);
      final controller = pageView.controller!;

      expect(controller.page, 1);

      // normal process
      await tester.pump();
      await tester.tapAt(const Offset(760.0, 500.0));
      await tester.pumpAndSettle();

      expect(controller.page, 2);

      await tester.pump(const Duration(milliseconds: 2000));
    });

    testWidgets('a photo that is hidden meanwhile leaves the memory, and the next one takes its place', (tester) async {
      final memory = newMemory(type: MemoryKind.onThisDay, memoryAt: DateTime(2025, 10, 7));
      final [first, second, third] = memory.assets.map((asset) => asset.id).toList();
      final visible = StreamController<Set<String>>();
      addTearDown(visible.close);
      when(
        () => context.repository.remoteAsset.repo.watchVisible(any(that: unorderedEquals([first, second, third]))),
      ).thenAnswer((_) => visible.stream);
      for (final asset in memory.assets) {
        when(() => context.service.asset.service.watchAsset(asset)).thenAnswer((_) => const Stream<BaseAsset?>.empty());
      }
      List<String> cards() =>
          tester.widgetList<MemoryCard>(find.byType(MemoryCard)).map((card) => card.asset.id).toList();

      await pumpPage(tester, [memory]);
      visible.add({first, second, third});
      await tester.pump();
      await tester.tapAt(const Offset(760.0, 500.0));
      await tester.pumpAndSettle();
      expect(cards(), [second]);

      visible.add({first, third});
      await tester.pump();
      await tester.pump();
      expect(cards(), [third]);

      visible.add({first, second, third});
      await tester.pump();
      await tester.pump();
      expect(cards(), [third], reason: 'after Undo the photo in front stays');

      await tester.pump(const Duration(milliseconds: 2000));
    });

    testWidgets('a photo is taken out of the memory, not deleted; with fewer than three the memory goes', (
      tester,
    ) async {
      final drime = DrimeService.instance = _Drime();
      final memory = newMemory(type: MemoryKind.trip, memoryAt: DateTime(2025, 10, 7), personName: 'Italy');
      final other = newMemory(type: MemoryKind.bestOf, memoryAt: DateTime(2024));
      for (final asset in [...memory.assets, ...other.assets]) {
        when(() => context.service.asset.service.watchAsset(asset)).thenAnswer((_) => const Stream<BaseAsset?>.empty());
      }
      when(
        () => context.repository.remoteAsset.repo.watchVisible(any()),
      ).thenAnswer((_) => const Stream<Set<String>>.empty());
      await pumpPage(tester, [memory, other]);
      await tester.pump();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      expect(find.text('Show Italy less'), findsOneWidget);
      await tester.tap(find.text('Remove photo from this memory'));
      await tester.pumpAndSettle();
      expect(drime.changes.single, {
        'action': 'remove',
        'id': memory.id,
        'ids': [memory.assets.first.id],
      });
      final card = tester.widget<MemoryCard>(find.byType(MemoryCard));
      expect(card.memory.id, other.id);
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
