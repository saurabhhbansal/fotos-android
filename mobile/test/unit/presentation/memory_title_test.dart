import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_title.widget.dart';

import '../factories/remote_asset_factory.dart';
import 'presentation_context.dart';

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() async => await context.dispose());

  Memory newMemory({required MemoryKind type, required int year, String? personName, String? title}) {
    final photo = RemoteAssetFactory.create();
    return Memory(
      id: 'memory-1',
      kind: type,
      year: year,
      name: personName,
      title: title,
      date: DateTime.now(),
      assets: [photo],
      cover: photo,
    );
  }

  Widget titleOf(Memory memory, {RemoteAsset? asset}) =>
      Builder(builder: (context) => Text(getMemoryTitle(context.t, memory, asset: asset)));

  RemoteAsset newAssetTakenIn(int year) =>
      RemoteAssetFactory.create().copyWith(createdAt: DateTime(year, 9, 28, 12).toUtc());

  group('getMemoryTitle', () {
    testWidgets('returns years ago for an on this day memory', (tester) async {
      final memory = newMemory(type: MemoryKind.onThisDay, year: DateTime.now().year - 3);

      await tester.pumpTestWidget(context, titleOf(memory));

      expect(find.text('3 years ago'), findsOneWidget);
    });

    testWidgets('returns the person name for a birthday memory', (tester) async {
      final memory = newMemory(type: MemoryKind.birthday, year: 1990, personName: 'Alice');

      await tester.pumpTestWidget(context, titleOf(memory));

      expect(find.text("Alice's birthday"), findsOneWidget);
    });

    testWidgets('returns unknown for a birthday memory without a person name', (tester) async {
      final memory = newMemory(type: MemoryKind.birthday, year: 1990);

      await tester.pumpTestWidget(context, titleOf(memory));

      expect(find.text('Unknown'), findsOneWidget);
    });

    for (final (age, expected) in [(1, "Alice's birthday · 1 year old"), (20, "Alice's birthday · 20 years old")]) {
      testWidgets('returns "$expected" for an asset taken at age $age', (tester) async {
        final memory = newMemory(type: MemoryKind.birthday, year: 1990, personName: 'Alice');

        await tester.pumpTestWidget(context, titleOf(memory, asset: newAssetTakenIn(1990 + age)));

        expect(find.text(expected), findsOneWidget);
      });
    }

    testWidgets('omits the age for an asset taken in the birth year', (tester) async {
      final memory = newMemory(type: MemoryKind.birthday, year: 1990, personName: 'Alice');

      await tester.pumpTestWidget(context, titleOf(memory, asset: newAssetTakenIn(1990)));

      expect(find.text("Alice's birthday"), findsOneWidget);
    });

    testWidgets('names every kind, and takes the name somebody gave', (tester) async {
      for (final (kind, name, title, expected) in [
        (MemoryKind.bestOf, null, null, 'Best of 2025'),
        (MemoryKind.season, 'autumn', null, 'Autumn 2025'),
        (MemoryKind.trip, 'Italy', null, 'Italy 2025'),
        (MemoryKind.trip, null, null, 'Trip 2025'),
        (MemoryKind.town, 'Agra', null, 'Agra over the years'),
        (MemoryKind.trip, 'Italy', 'Honeymoon', 'Honeymoon'),
      ]) {
        final memory = newMemory(type: kind, year: 2025, personName: name, title: title);
        await tester.pumpTestWidget(context, titleOf(memory));
        expect(find.text(expected), findsOneWidget);
      }
    });

    testWidgets('ignores the asset for an on this day memory', (tester) async {
      final memory = newMemory(type: MemoryKind.onThisDay, year: DateTime.now().year - 3);

      await tester.pumpTestWidget(context, titleOf(memory, asset: newAssetTakenIn(2015)));

      expect(find.text('3 years ago'), findsOneWidget);
    });
  });
}
