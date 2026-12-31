import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:immich_mobile/models/albums/album_search.model.dart';
import 'package:immich_mobile/providers/album/album_sort_by_options.provider.dart';

part 'album_filter.utils.freezed.dart';

@freezed
abstract class AlbumFilter with _$AlbumFilter {
  const factory AlbumFilter({required QuickFilterMode mode, String? userId, String? query}) = _AlbumFilter;
}

@freezed
abstract class AlbumSort with _$AlbumSort {
  /// As it was stored
  factory AlbumSort.of(AlbumSortMode mode, {required bool isReverse}) => switch (mode) {
    AlbumSortMode.mostRecent => AlbumSort(mode: AlbumSortMode.lastModified, isReverse: isReverse),
    AlbumSortMode.mostOldest => AlbumSort(mode: AlbumSortMode.created, isReverse: !isReverse),
    _ => AlbumSort(mode: mode, isReverse: isReverse),
  };

  const factory AlbumSort({required AlbumSortMode mode, @Default(false) bool isReverse}) = _AlbumSort;
}
