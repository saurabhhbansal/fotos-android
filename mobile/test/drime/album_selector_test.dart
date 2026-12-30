import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/models/albums/album_search.model.dart';
import 'package:immich_mobile/presentation/widgets/album/album_selector.widget.dart';
import 'package:immich_mobile/providers/album/album_sort_by_options.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../service.mocks.dart';
import '../unit/factories/remote_album_factory.dart';
import '../unit/mocks.dart';
import '../unit/presentation/presentation_context.dart';

void main() {
  late PresentationContext context;
  late RemoteAlbum own;
  late RemoteAlbum copy;
  late RemoteAlbum theirs;
  late RemoteAlbum readOnly;

  setUp(() async {
    context = await PresentationContext.create();
    final me = context.currentUser.id;
    String id(int folder) => '00000000-0000-4000-8005-00000000000$folder';
    own = RemoteAlbumFactory.create(name: 'Summer', ownerId: me);
    copy = RemoteAlbumFactory.create(id: id(1), name: 'Summer', ownerId: me);
    theirs = RemoteAlbumFactory.create(id: id(2), name: 'Wedding', ownerName: 'Anna');
    readOnly = RemoteAlbumFactory.create(id: id(3), name: 'Concert', ownerName: 'Ben');

    final service = context.service.album.service;
    final mocks = RepositoryMocks();
    final real = RemoteAlbumService(mocks.remoteAlbum, mocks.albumApi, MockForegroundUploadService());
    registerFallbackValue(AlbumSortMode.created);
    registerFallbackValue(QuickFilterMode.all);
    registerFallbackValue(<RemoteAlbum>[]);
    when(service.getAll).thenAnswer((_) async => [own, copy, theirs, readOnly]);
    when(
      () => service.sortAlbums(any(), any(), isReverse: any(named: 'isReverse')),
    ).thenAnswer((call) async => call.positionalArguments.first as List<RemoteAlbum>);
    when(() => service.searchAlbums(any(), any(), any(), any())).thenAnswer(
      (call) => real.searchAlbums(
        call.positionalArguments[0] as List<RemoteAlbum>,
        call.positionalArguments[1] as String,
        call.positionalArguments[2] as String?,
        call.positionalArguments[3] as QuickFilterMode,
      ),
    );
    when(() => service.getUserRole(theirs.id, any())).thenAnswer((_) async => AlbumUserRole.editor);
    when(() => service.getUserRole(readOnly.id, any())).thenAnswer((_) async => AlbumUserRole.viewer);
    when(() => context.service.asset.service.getRemoteAsset(any())).thenAnswer((_) async => null);
  });
  tearDown(() => context.dispose());

  Future<void> show(WidgetTester tester, Widget selector) async {
    await tester.pumpTestWidget(context, Scaffold(body: CustomScrollView(slivers: [selector])));
    await tester.pumpAndSettle();
  }

  testWidgets('adding: albums of the library here, those other people see in a list of their own', (tester) async {
    final chosen = <String>[];
    await show(tester, AlbumSelector.forAdding(onAlbumSelected: (album) => chosen.add(album.id)));
    expect(find.text('Summer'), findsOneWidget);
    expect(find.text('Wedding'), findsNothing);
    await tester.tap(find.text('Summer'));
    expect(chosen, [own.id]);

    await tester.tap(find.text('Add to shared album'));
    await tester.pumpAndSettle();
    expect(chosen, [own.id], reason: 'nothing is chosen yet');
    expect(find.text('Wedding'), findsOneWidget);
    expect(find.text('Concert'), findsNothing, reason: 'the owner does not allow it');
    await tester.tap(find.text('Summer').last);
    await tester.pumpAndSettle();
    expect(chosen, [own.id, copy.id]);
  });

  testWidgets('the list of all albums says which are shared, and can show them apart', (tester) async {
    await show(tester, AlbumSelector(onAlbumSelected: (_) {}));
    expect(find.text('Summer'), findsNWidgets(2));
    expect(find.textContaining('Owned'), findsOneWidget);
    expect(find.textContaining('Shared by you'), findsOneWidget);
    expect(find.textContaining('Shared by Anna'), findsOneWidget);

    await tester.tap(find.text('Shared'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Owned'), findsNothing);
    expect(find.text('Wedding'), findsOneWidget);

    await tester.tap(find.text('My albums'));
    await tester.pumpAndSettle();
    expect(find.text('Summer'), findsOneWidget);
    expect(find.textContaining('Shared by'), findsNothing);
  });
}
