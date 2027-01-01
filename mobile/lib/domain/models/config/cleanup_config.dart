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

    /// How old a photo has to be before Free Up Space takes it, in days; 0: all of them
    @Default(30) int cutoffDaysAgo,
    @Default(false) bool defaultsInitialized,

    /// The person was told why Android asks about the original after an edit.
    @Default(false) bool editExplained,

    /// Small previews of the photos that are only in Drime are kept on the phone, loaded ahead.
    @Default(true) bool offlinePreviews,
  }) = _CleanupConfig;
}
