import 'package:immich_mobile/data/server/api_repository.dart';
import 'package:immich_mobile/drime/smart/search_plan.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/utils/option.dart';
import 'package:openapi/api.dart' hide SearchFilter;

class SearchApiRepository extends ApiRepository {
  final SearchApi _api;

  const SearchApiRepository(this._api);

  static AssetTypeEnum? _type(SearchFilter filter) => switch (filter.mediaType) {
    .image => .IMAGE,
    .video => .VIDEO,
    _ => null,
  };

  /// Drime has no tags: what the API has no field for goes along as such ([SearchTags])
  static Optional<List<String>?> _tags(SearchFilter filter) => Optional.present([
    ...?filter.tags?.map((tag) => tag.id),
    ...filter.kinds.map(SearchTags.kind),
    if (filter.area case final area?) SearchTags.area(area),
    if (filter.onlyText) SearchTags.onlyText,
  ]);

  static SmartSearchDto smartBody(SearchFilter filter, int page) {
    final type = _type(filter);
    return SmartSearchDto(
      query: filter.context == null ? const Optional.absent() : Optional.present(filter.context),
      queryAssetId: filter.assetId == null ? const Optional.absent() : Optional.present(filter.assetId),
      language: filter.language == null ? const Optional.absent() : Optional.present(filter.language),
      country: filter.location.country == null ? const Optional.absent() : Optional.present(filter.location.country),
      state: filter.location.state == null ? const Optional.absent() : Optional.present(filter.location.state),
      city: filter.location.city == null ? const Optional.absent() : Optional.present(filter.location.city),
      make: filter.camera.make == null ? const Optional.absent() : Optional.present(filter.camera.make),
      model: filter.camera.model == null ? const Optional.absent() : Optional.present(filter.camera.model),
      takenAfter: filter.date.takenAfter == null ? const Optional.absent() : Optional.present(filter.date.takenAfter),
      takenBefore: filter.date.takenBefore == null
          ? const Optional.absent()
          : Optional.present(filter.date.takenBefore),
      visibility: const Optional.present(AssetVisibility.timeline),
      rating: filter.rating.rating.toOptional(),
      isFavorite: filter.display.isFavorite ? const Optional.present(true) : const Optional.absent(),
      isNotInAlbum: filter.display.isNotInAlbum ? const Optional.present(true) : const Optional.absent(),
      personIds: Optional.present(filter.people.map((e) => e.id).toList()),
      tagIds: _tags(filter),
      albumIds: Optional.present(filter.albums.keys.toList()),
      type: type == null ? const Optional.absent() : Optional.present(type),
      page: Optional.present(page),
      size: const Optional.present(100),
    );
  }

  Future<SearchResponseDto?> search(SearchFilter filter, int page) {
    final type = _type(filter);
    if ((filter.context != null && filter.context!.isNotEmpty) ||
        (filter.assetId != null && filter.assetId!.isNotEmpty)) {
      return _api.searchSmart(smartBody(filter, page));
    }

    return _api.searchAssets(
      MetadataSearchDto(
        originalFileName: filter.filename != null && filter.filename!.isNotEmpty
            ? Optional.present(filter.filename)
            : const Optional.absent(),
        country: filter.location.country == null ? const Optional.absent() : Optional.present(filter.location.country),
        description: filter.description != null && filter.description!.isNotEmpty
            ? Optional.present(filter.description)
            : const Optional.absent(),
        ocr: filter.ocr != null && filter.ocr!.isNotEmpty ? Optional.present(filter.ocr) : const Optional.absent(),
        state: filter.location.state == null ? const Optional.absent() : Optional.present(filter.location.state),
        city: filter.location.city == null ? const Optional.absent() : Optional.present(filter.location.city),
        make: filter.camera.make == null ? const Optional.absent() : Optional.present(filter.camera.make),
        model: filter.camera.model == null ? const Optional.absent() : Optional.present(filter.camera.model),
        takenAfter: filter.date.takenAfter == null ? const Optional.absent() : Optional.present(filter.date.takenAfter),
        takenBefore: filter.date.takenBefore == null
            ? const Optional.absent()
            : Optional.present(filter.date.takenBefore),
        visibility: const Optional.present(AssetVisibility.timeline),
        rating: filter.rating.rating.toOptional(),
        isFavorite: filter.display.isFavorite ? const Optional.present(true) : const Optional.absent(),
        isNotInAlbum: filter.display.isNotInAlbum ? const Optional.present(true) : const Optional.absent(),
        personIds: Optional.present(filter.people.map((e) => e.id).toList()),
        tagIds: _tags(filter),
        albumIds: Optional.present(filter.albums.keys.toList()),
        type: type == null ? const Optional.absent() : Optional.present(type),
        page: Optional.present(page),
        size: const Optional.present(1000),
      ),
    );
  }

  Future<List<String>?> getSearchSuggestions(
    SearchSuggestionType type, {
    String? country,
    String? state,
    String? make,
    String? model,
  }) => _api.getSearchSuggestions(type, country: country, state: state, make: make, model: model);
}
