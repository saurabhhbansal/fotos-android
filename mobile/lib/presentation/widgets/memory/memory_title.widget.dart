import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:intl/intl.dart';

/// [asset] adds the age at that asset to birthday titles
String getMemoryTitle(Translations t, Memory memory, {BaseAsset? asset}) {
  final year = memory.year ?? memory.date.year;
  final name = memory.name ?? '';
  return switch (memory.kind) {
    _ when memory.title?.isNotEmpty ?? false => memory.title!,
    // a favorite stays on other days
    MemoryKind.onThisDay when !memory.isToday => DateFormat.yMMMMd(resolvedDateTimeLocale()).format(memory.date),
    MemoryKind.onThisDay => t.years_ago(years: DateTime.now().year - year),
    MemoryKind.trip => t.memory_trip(place: name.isEmpty ? t.trip : name, date: '$year'),
    MemoryKind.bestOf => t.memory_best_of(date: '$year'),
    MemoryKind.season => switch (name) {
      'spring' => t.memory_spring(date: '$year'),
      'summer' => t.memory_summer(date: '$year'),
      'autumn' => t.memory_autumn(date: '$year'),
      _ => t.memory_winter(date: '$year'),
    },
    MemoryKind.town => t.memory_town(town: name),
    MemoryKind.birthday => _getBirthdayTitle(t, name, year, asset),
    MemoryKind.custom => t.memory,
  };
}

String _getBirthdayTitle(Translations t, String name, int yearOfBirth, BaseAsset? asset) {
  if (name.isEmpty) {
    return t.unknown;
  }

  final age = asset == null ? null : asset.createdAt.toLocal().year - yearOfBirth;
  if (age == null || age < 1) {
    return t.birthday_memory_title(name: name);
  }

  return t.birthday_memory_title_with_age(name: name, age: age);
}

class MemoryTitle extends StatelessWidget {
  final Memory memory;
  final TextStyle? style;

  /// With the days its photos are from
  final bool showDates;

  const MemoryTitle({super.key, required this.memory, this.style, this.showDates = false});

  @override
  Widget build(BuildContext context) {
    final assets = memory.assets;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (memory.kind == MemoryKind.birthday) ...[
          Icon(Icons.cake_rounded, color: style?.color, size: 20),
          const SizedBox(height: 4),
        ],
        Text(getMemoryTitle(context.t, memory), style: style, maxLines: 3, overflow: TextOverflow.ellipsis),
        if (showDates && assets.isNotEmpty)
          Text(
            DateRangeFormatting.formatDateRange(assets.first.createdAt.toLocal(), assets.last.createdAt.toLocal()),
            style: style?.copyWith(fontSize: 12, fontWeight: FontWeight.w400),
          ),
      ],
    );
  }
}
