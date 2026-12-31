import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/memory_rules.dart';

/// The kinds that Immich's server knows. The database still has a table for them; Fotos keeps its memories elsewhere.
enum MemoryTypeEnum {
  // do not change this order!
  onThisDay,
  birthday,
}

/// Photos of a day, a trip, a year, a town or a person that the app put together, or that somebody chose. How they are
/// picked is in [MemoryRules].
class Memory {
  final String id;
  final MemoryKind kind;

  /// Of the photos; of a birthday the year of birth
  final int? year;

  /// Of the trip, the town, the season or the person
  final String? name;
  final String? personId;

  /// As the person called it
  final String? title;
  final DateTime date;
  final bool isFavorite;

  /// Oldest first
  final List<BaseAsset> assets;

  /// The one that stands for it
  final BaseAsset cover;

  const Memory({
    required this.id,
    required this.kind,
    required this.date,
    required this.assets,
    required this.cover,
    this.year,
    this.name,
    this.personId,
    this.title,
    this.isFavorite = false,
  });

  bool get isToday {
    final now = DateTime.now();
    return (date.year, date.month, date.day) == (now.year, now.month, now.day);
  }

  Memory copyWith({List<BaseAsset>? assets, BaseAsset? cover, String? title, bool? isFavorite}) {
    final photos = assets ?? this.assets;
    final front = cover ?? this.cover;
    return Memory(
      id: id,
      kind: kind,
      date: date,
      year: year,
      name: name,
      personId: personId,
      title: title ?? this.title,
      isFavorite: isFavorite ?? this.isFavorite,
      assets: photos,
      cover: photos.any((photo) => photo.id == front.id) || photos.isEmpty ? front : photos.first,
    );
  }
}
