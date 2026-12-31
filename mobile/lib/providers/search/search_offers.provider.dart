import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/drime/smart/fold.dart';
import 'package:immich_mobile/drime/smart/search_offer.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';

const SearchOffers noOffers = (offers: [], found: [], winter: null);

SearchOffer _album(RemoteAlbum album) =>
    (type: .album, id: album.id, name: album.name, updatedAt: null, area: null, country: null);

/// For what is typed, and the words that were chosen already (one in a line)
final searchOffersProvider = FutureProvider.autoDispose.family<SearchOffers, ({String query, String words})>((
  ref,
  typed,
) async {
  final albums = ref.watch(remoteAlbumProvider.select((state) => state.albums));
  final words = typed.words.split('\n').where((word) => word.isNotEmpty).toList();
  final known = await DrimeService.instance.searchOffers(typed.query, words);
  final query = foldText(typed.query).trim();
  final chosen = words.map(foldText);
  final fitting = [
    for (final album in albums)
      if (foldText(album.name) case final name
          when query.isNotEmpty && (name.startsWith(query) || name.split(' ').any((word) => word.startsWith(query))))
        // the photos of others are not in the library, only their album can be opened
        if (!SharedAlbums.isId(album.id)) _album(album),
  ];
  final at = known.offers.indexWhere(
    (offer) => const {SearchOfferType.folder, SearchOfferType.kind, SearchOfferType.year}.contains(offer.type),
  );
  return (
    offers: [...known.offers]..insertAll(at < 0 ? known.offers.length : at, fitting.take(3)),
    found: [
      for (final album in albums)
        if (foldText(album.name) case final name
            when query.isNotEmpty && name.contains(query) || chosen.any(name.contains))
          _album(album),
      ...known.found,
    ],
    winter: known.winter,
  );
});

/// How many of the found photos have what was typed in the text on them
final textHitsProvider = FutureProvider.autoDispose.family<int, SearchFilter>(
  (ref, filter) async => (filter.context ?? '').trim().isEmpty
      ? 0
      : DrimeService.instance.countText(SearchApiRepository.smartBody(filter, 1).toJson()),
);

/// Those of [names] (one in a line) that are shown now
final searchCoversProvider = FutureProvider.autoDispose.family<Map<String, BaseAsset>, String>(
  (ref, names) => photosByName(ref.watch(driftProvider), names.split('\n').where((name) => name.isNotEmpty)),
);

/// The photo looked at last, and the one shared last
final recentCoverProvider = FutureProvider.autoDispose.family<BaseAsset?, PhotoKind>(
  (ref, kind) async => (await ref.watch(photosOfKindProvider(kind).future)).firstOrNull,
);
