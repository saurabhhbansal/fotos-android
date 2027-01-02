import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/library_arrangement.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/presentation/pages/arrange_library.page.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/providers/infrastructure/remote_album.provider.dart';
import 'package:immich_mobile/providers/library_arrangement.provider.dart';

import '../unit/presentation/presentation_context.dart';

class _Albums extends RemoteAlbumNotifier {
  @override
  RemoteAlbumState build() => const RemoteAlbumState(albums: []);
}

void main() {
  test('the own order survives an update that adds something', () {
    const known = ['memories', 'pinned', 'albums', 'people', 'trips'];
    expect(LibraryArrangement.all([], known), known);
    expect(LibraryArrangement.all(['trips', 'memories', 'gone', 'trips'], known), [
      'trips',
      'memories',
      'pinned',
      'albums',
      'people',
    ]);
    expect(LibraryArrangement.all(['people', 'albums', 'pinned'], known), [
      'people',
      'trips',
      'albums',
      'pinned',
      'memories',
    ]);
  });

  test('what is not shown keeps its place when something else is moved', () {
    expect(LibraryArrangement.merge(['a', 'b', 'c', 'd'], ['d', 'a', 'c']), ['d', 'b', 'a', 'c']);
  });

  testWidgets('kinds are pinned, moved and taken away, and it is still there the next time', (tester) async {
    final context = await tester.runAsync(PresentationContext.create);
    addTearDown(context!.dispose);
    await tester.pumpTestWidget(
      context,
      const ArrangeLibraryPage(),
      overrides: [
        remoteAlbumProvider.overrideWith(_Albums.new),
        photoKindsProvider.overrideWith(
          (ref) async => {PhotoKind.videos: 3, PhotoKind.screenshots: 1, PhotoKind.receipts: 2},
        ),
      ],
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(ArrangeLibraryPage)));

    LibraryArrangement library() => container.read(libraryArrangementProvider);
    // (one without photos keeps its place, and is not listed)
    expect(find.byTooltip('Unpin'), findsNWidgets(2));
    await tester.tap(find.text('Suggestions'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Receipts').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Receipts').first);
    await tester.pumpAndSettle();
    expect(library().pinned, ['recentlySaved', 'videos', 'screenshots', 'receipts']);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 2000));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Unpin').first);
    await tester.pumpAndSettle();
    expect(library().pinned, ['recentlySaved', 'screenshots', 'receipts']);

    container.read(libraryArrangementProvider.notifier)
      ..move(.sections, LibrarySection.values, [LibrarySection.recentDays, LibrarySection.cards])
      ..fold(.utilities, true)
      ..noteOpened('album');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    container.invalidate(libraryArrangementProvider);
    final kept = library();
    expect(kept.inOrder(.sections, LibrarySection.values).take(3), [
      LibrarySection.pinned,
      LibrarySection.recentDays,
      LibrarySection.cards,
    ]);
    expect((kept.pinned.length, kept.folded.single, kept.opened['album']), (3, 'utilities', 1));

    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();
    expect(library().pinned, LibraryArrangement.pinnedAtFirst);
  });
}
