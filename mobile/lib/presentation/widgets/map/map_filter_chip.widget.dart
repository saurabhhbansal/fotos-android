import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/map/map.state.dart';

/// Says that the map doesn't show all photos (that stays from one visit to the next), and shows them all again.
class MapFilterChip extends ConsumerWidget {
  const MapFilterChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final map = ref.watch(mapStateProvider);
    if (!map.isFiltered) {
      return const SizedBox.shrink();
    }
    final format = DateFormat.yMMMd(resolvedDateTimeLocale());
    final (from, to) = (map.timeRange.from, map.timeRange.to);
    final limits = [
      if (map.onlyFavorites) context.t.only_favorites,
      if (from != null || to != null)
        [from == null ? '' : format.format(from), to == null ? '' : format.format(to)].join(' – ').trim()
      else if (map.relativeDays > 0)
        switch (map.relativeDays) {
          1 => context.t.map_settings_date_range_option_day,
          < 365 && final days => context.t.map_settings_date_range_option_days(days: days),
          < 730 => context.t.map_settings_date_range_option_year,
          final days => context.t.map_settings_date_range_option_years(years: days ~/ 365),
        },
    ];
    return InputChip(
      avatar: const Icon(Icons.filter_alt_outlined),
      label: Text(limits.join(', ')),
      deleteButtonTooltipMessage: context.t.clear,
      onDeleted: ref.read(mapStateProvider.notifier).showEverything,
    );
  }
}
