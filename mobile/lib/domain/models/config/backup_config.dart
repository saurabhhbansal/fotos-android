import 'package:flutter/foundation.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'backup_config.freezed.dart';

@freezed
abstract class BackupConfig with _$BackupConfig {
  const factory BackupConfig({
    @Default(false) bool enabled,
    @Default(false) bool useCellularForVideos,
    @Default(false) bool useCellularForPhotos,
    @Default(false) bool requireCharging,
    @Default(30) int triggerDelay,
    @Default(false) bool syncAlbums,

    /// See `BackupScope`. null: nobody chose yet
    String? scope,

    /// The person was asked whether to back up, and answered
    @Default(false) bool decided,

    /// Whether the backup goes on after the app is left
    @Default(true) bool continues,

    /// The backup waits until then, and goes on by itself
    DateTime? pausedUntil,

    /// Tell what became of the backup while the app was closed
    @Default(false) bool notify,
  }) = _BackupConfig;
}
