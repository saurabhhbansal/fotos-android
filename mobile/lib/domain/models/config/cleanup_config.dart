import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:immich_mobile/constants/enums.dart';

part 'cleanup_config.freezed.dart';

@freezed
abstract class CleanupConfig with _$CleanupConfig {
  const factory CleanupConfig({
    @Default(true) bool keepFavorites,

    /// A small copy of a photo stays on the phone when the original is removed.
    @Default(true) bool smallCopies,
    @Default(AssetKeepType.none) AssetKeepType keepMediaType,
    @Default([]) List<String> keepAlbumIds,
    @Default(-1) int cutoffDaysAgo,
    @Default(false) bool defaultsInitialized,

    /// The person was told why Android asks about the original after an edit.
    @Default(false) bool editExplained,
  }) = _CleanupConfig;
}
