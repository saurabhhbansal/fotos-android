import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/providers/search/search_filter.provider.dart';
import 'package:immich_mobile/widgets/search/search_filter/common/dropdown.dart';
import 'package:openapi/api.dart';

class LocationPicker extends HookConsumerWidget {
  const LocationPicker({super.key, required this.onSelected, this.filter});

  final Function(Map<String, String?>) onSelected;
  final SearchLocationFilter? filter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final countryTextController = useTextEditingController(text: filter?.country);
    final cityTextController = useTextEditingController(text: filter?.city);

    final selectedCountry = useState<String?>(filter?.country);
    final selectedCity = useState<String?>(filter?.city);

    final countries = ref.watch(
      getSearchSuggestionsProvider(
        SearchSuggestionArgs(type: SearchSuggestionType.country, locationCountry: selectedCountry.value),
      ),
    );

    final cities = ref.watch(
      getSearchSuggestionsProvider(
        SearchSuggestionArgs(type: SearchSuggestionType.city, locationCountry: selectedCountry.value),
      ),
    );

    return Column(
      children: [
        SearchDropdown(
          dropdownMenuEntries: switch (countries) {
            AsyncError() => [],
            AsyncData(:final value) => value.map((e) => DropdownMenuEntry(value: e, label: e)).toList(),
            _ => [],
          },
          label: Text(context.t.country),
          controller: countryTextController,
          onSelected: (value) {
            if (value.toString() == selectedCountry.value) {
              return;
            }
            selectedCountry.value = value.toString();
            cityTextController.value = TextEditingValue.empty;
            onSelected({'country': selectedCountry.value, 'city': null});
          },
        ),
        const SizedBox(height: 16),
        SearchDropdown(
          dropdownMenuEntries: switch (cities) {
            AsyncError() => [],
            AsyncData(:final value) => value.map((e) => DropdownMenuEntry(value: e, label: e)).toList(),
            _ => [],
          },
          label: Text(context.t.city),
          controller: cityTextController,
          onSelected: (value) {
            selectedCity.value = value.toString();
            onSelected({'country': selectedCountry.value, 'city': selectedCity.value});
          },
        ),
      ],
    );
  }
}
