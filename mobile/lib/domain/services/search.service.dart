import 'package:immich_mobile/domain/models/search_result.model.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/extensions/asset_extensions.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:logging/logging.dart';
import 'package:openapi/api.dart' show SearchSuggestionType;

class SearchService {
  final _log = Logger("SearchService");
  final SearchApiRepository _searchApiRepository;

  final LocalAssetRepository _localAssetRepository;

  SearchService(this._searchApiRepository, this._localAssetRepository);

  /// What there is to filter by: the countries, states and cities of the photos, or their cameras
  Future<List<String>> getSearchSuggestions(
    SearchSuggestionType type, {
    String? country,
    String? make,
    String? model,
  }) async {
    try {
      return await _searchApiRepository.getSearchSuggestions(type, country: country, make: make, model: model) ??
          const [];
    } catch (error, stackTrace) {
      _log.warning("The search suggestions could not be read", error, stackTrace);
      return const [];
    }
  }

  Future<SearchResult?> search(SearchFilter filter, int page) async {
    try {
      final response = await _searchApiRepository.search(filter, page);

      if (response == null || response.assets.items.isEmpty) {
        return null;
      }

      final items = response.assets.items;
      final onlyHere = await _localAssetRepository.getOnlyHere(
        items.map((item) => item.id).where(SmartIndex.isPhoneId),
      );
      return SearchResult(
        assets: [
          for (final item in items)
            if (SmartIndex.isPhoneId(item.id)) ?onlyHere[item.id] else item.toDto(),
        ],
        nextPage: response.assets.nextPage?.toInt(),
      );
    } catch (error, stackTrace) {
      _log.severe("Failed to search for assets", error, stackTrace);
    }
    return null;
  }
}
