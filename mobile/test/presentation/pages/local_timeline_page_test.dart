import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/presentation/pages/local_timeline.page.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

import '../../medium/repository_context.dart';
import '../../unit/presentation/presentation_context.dart';
import '../../widget_tester_extensions.dart';

void main() {
  late PresentationContext context;
  late MediumRepositoryContext database;

  setUp(() async {
    context = await PresentationContext.create();
    database = MediumRepositoryContext();
  });

  tearDown(() async => context.dispose());

  testWidgets('excludes a phone album from All Photos and takes it back', (tester) async {
    final id = (await database.newLocalAlbum(name: 'WhatsApp Images')).id;
    final asset = await database.newLocalAsset();
    await database.newLocalAlbumAsset(albumId: id, assetId: asset.id);
    final repository = LocalAlbumRepository(database.db);
    Future<LocalAlbum> album() async => (await repository.getAll()).single;

    final router = RootStackRouter.build(
      routes: [
        AutoRoute(
          initial: true,
          page: PageInfo(
            'Album',
            builder: (_) => FutureBuilder(
              future: album(),
              builder: (_, snapshot) => snapshot.hasData ? LocalTimelinePage(album: snapshot.data!) : const SizedBox(),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpConsumerWidget(
      Router.withConfig(config: router.config()),
      overrides: [driftProvider.overrideWith(driftOverride(database.db))],
    );

    for (final isExcluded in [true, false]) {
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(isExcluded ? Icons.check_box_outline_blank_rounded : Icons.check_box_rounded));
      await tester.pumpAndSettle();
      expect((await album()).isExcludedFromTimeline, isExcluded);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.text(
          isExcluded ? 'This album is now left out of All Photos' : 'This album is no longer left out of All Photos',
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }
  });
}
