import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart/search_offer.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/presentation/pages/search/paginated_search.provider.dart';
import 'package:immich_mobile/presentation/pages/search/search.page.dart';
import 'package:immich_mobile/providers/infrastructure/trips.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../unit/presentation/presentation_context.dart';

/// Server info whose features arrive after the page is built, like on a slow or late connection
class DelayedServerInfoNotifier extends ServerInfoNotifier {
  DelayedServerInfoNotifier(super.serverInfoService);

  void enableSmartSearch() => state = state.copyWith(serverFeatures: state.serverFeatures.copyWith(smartSearch: true));
}

class _Drime extends DrimeService {
  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<SearchOffers> searchOffers(String query, List<String> words) async {
    SearchOffer offer(SearchOfferType type, String name) =>
        (type: type, id: name, name: name, updatedAt: null, area: null, country: null);
    return query.isEmpty && words.isEmpty
        ? (offers: [offer(.city, 'Lisbon')], found: const <SearchOffer>[], winter: null)
        : (offers: [offer(.kind, 'screenshots')], found: [offer(.kind, 'selfies')], winter: null);
  }

  @override
  Future<int> countText(Map<String, Object?> search) async => 3;

  @override
  Future<List<String>> photosOfKind(PhotoKind kind) async => const [];
}

class _Searched extends Mock implements SearchService {}

void main() {
  late PresentationContext context;

  setUp(() async {
    context = await PresentationContext.create();
    DrimeService.instance = _Drime();
  });

  tearDown(() async => context.dispose());

  final contextSearchIcon = find.byIcon(Icons.image_search_rounded);
  final filenameSearchIcon = find.byIcon(Icons.abc_rounded);

  /// What waits to be tried again ends with the page.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
  }

  Future<DelayedServerInfoNotifier> pumpSearchPage(WidgetTester tester) async {
    final serverInfo = DelayedServerInfoNotifier(context.service.serverInfo);
    await tester.pumpTestWidget(
      context,
      const SearchPage(),
      overrides: [
        serverInfoProvider.overrideWith((ref) => serverInfo),
        tripsProvider.overrideWith((ref) async => const []),
      ],
    );
    return serverInfo;
  }

  testWidgets('uses context search once smart search is reported by the server', (tester) async {
    final serverInfo = await pumpSearchPage(tester);
    expect(filenameSearchIcon, findsOneWidget);

    serverInfo.enableSmartSearch();
    await tester.pumpAndSettle();

    expect(contextSearchIcon, findsOneWidget);
    expect(filenameSearchIcon, findsNothing);
    await close(tester);
  });

  testWidgets('keeps the search type selected by the user', (tester) async {
    final serverInfo = await pumpSearchPage(tester);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.text_snippet_outlined));
    await tester.pumpAndSettle();

    serverInfo.enableSmartSearch();
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.text_snippet_outlined), findsOneWidget);
    expect(contextSearchIcon, findsNothing);
    await close(tester);
  });

  testWidgets('looks for what is typed a moment after the last letter, and offers what the library has', (
    tester,
  ) async {
    registerFallbackValue(
      const SearchFilter(
        people: {},
        location: SearchLocationFilter(),
        camera: SearchCameraFilter(),
        date: SearchDateFilter(),
        rating: SearchRatingFilter(),
        display: SearchDisplayFilters(isNotInAlbum: false, isFavorite: false),
        mediaType: AssetType.other,
      ),
    );
    final service = _Searched();
    final filters = <SearchFilter>[];
    when(() => service.search(any(), any())).thenAnswer((call) async {
      filters.add(call.positionalArguments.first as SearchFilter);
      return null;
    });
    await tester.pumpTestWidget(
      context,
      const SearchPage(),
      overrides: [
        serverInfoProvider.overrideWith((ref) => DelayedServerInfoNotifier(context.service.serverInfo)),
        tripsProvider.overrideWith((ref) async => const []),
        paginatedSearchProvider.overrideWith(
          (ref) => PaginatedSearchNotifier(service, context.repository.remoteAsset.repo),
        ),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.text('Lisbon'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'scr');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byType(TextField), 'scre');
    await tester.pump(const Duration(milliseconds: 300));
    expect(filters, isEmpty);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(filters.single.filename, 'scre');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Text in photos (3)'), findsNothing, reason: 'a search by name finds no text');

    // the page of a kind can be opened, and the kind can be a filter
    await tester.tap(find.text('Albums and more (1)'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Selfies'), findsOneWidget);
    await tester.tap(find.text('Screenshots'));
    await tester.pump(const Duration(seconds: 1));
    expect(filters.last.kinds, {PhotoKind.screenshots});
    expect(filters.last.filename, '');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
    expect(find.widgetWithText(InputChip, 'Screenshots'), findsOneWidget);
    await close(tester);
  });
}
