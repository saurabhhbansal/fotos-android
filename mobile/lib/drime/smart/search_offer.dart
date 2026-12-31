import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/smart/search_plan.dart';

enum SearchOfferType { person, city, country, area, album, folder, kind, year }

/// Something the library has that fits what is typed, to look for or to open. `id`: of the person or album, the path of a
/// folder, the name of a kind, else what it is called.
typedef SearchOffer = ({
  SearchOfferType type,
  String id,
  String name,

  /// The picture of a person
  DateTime? updatedAt,
  SearchArea? area,
  String? country,
});

/// `found`: albums, people, folders and kinds to open. `winter`: the town with the most photos of winters
typedef SearchOffers = ({
  List<SearchOffer> offers,
  List<SearchOffer> found,
  ({String city, List<String> photos})? winter,
});

extension SearchOfferKind on SearchOffer {
  PhotoKind? get kind => PhotoKind.values.asNameMap()[id];
}

SearchOffers readOffers(Map<String, dynamic> json) {
  List<SearchOffer> read(Object? list) => [
    for (final one in (list as List? ?? const []).cast<Map<String, dynamic>>())
      if (SearchOfferType.values.asNameMap()[one['type']] case final type?)
        (
          type: type,
          id: one['id'] as String,
          name: one['name'] as String,
          updatedAt: DateTime.tryParse('${one['updatedAt']}'),
          area: type == .area
              ? (
                  name: one['name'] as String,
                  lat: (one['lat'] as num).toDouble(),
                  lon: (one['lon'] as num).toDouble(),
                  km: (one['km'] as num).toDouble(),
                )
              : null,
          country: one['country'] as String?,
        ),
  ];
  return (
    offers: read(json['offers']),
    found: read(json['found']),
    winter: switch (json['winter']) {
      {'city': final String city, 'ids': final List<dynamic> ids} => (city: city, photos: ids.cast<String>()),
      _ => null,
    },
  );
}
