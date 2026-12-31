import 'package:freezed_annotation/freezed_annotation.dart';

part 'share_config.freezed.dart';

/// What goes along when photos are shared. Stays as it was chosen, also for the next time.
@freezed
abstract class ShareConfig with _$ShareConfig {
  const factory ShareConfig({
    @Default(true) bool location,
    @Default(true) bool captions,

    /// JPEG and H.264, which open everywhere, instead of HEIC and HEVC
    @Default(false) bool compatible,

    /// The photo as it was taken, without the edits made in the app
    @Default(false) bool unedited,
  }) = _ShareConfig;

  const ShareConfig._();

  /// The file can't go out as it is.
  bool get needsProcessing => compatible || !location || !captions;
}
