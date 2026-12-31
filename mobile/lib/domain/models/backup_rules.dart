import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';

/// What stands in the way of a photo. Stored by its place in this list: only add to the end.
enum BackupIssueKind { network, server, file, phoneStorage, other }

/// Why a photo is not in Drime yet, and how often it was tried
class BackupIssue {
  final BackupIssueKind kind;
  final String reason;
  final int attempts;
  final DateTime last;

  const BackupIssue({required this.kind, required this.reason, required this.attempts, required this.last});

  bool isDue(DateTime now) => now.difference(last) >= BackupRules.retryDelay(kind, attempts);
}

/// The rules of the backup, as in the iPhone app
abstract final class BackupRules {
  /// A photo that fails is tried again after 15 minutes, 1, 4 and 16 hours, then daily; after a lost connection at once.
  static Duration retryDelay(BackupIssueKind kind, int attempts) => kind == .network
      ? Duration.zero
      : Duration(seconds: min(24 * 3600, 900 * pow(4, attempts.clamp(1, 10) - 1).toInt()));

  /// The rest of the run would fail in the same way: it stops after a few in a row instead of failing every photo.
  static bool endsRun(BackupIssueKind kind, {required int inARow}) => switch (kind) {
    .network || .server || .phoneStorage => inARow >= 4,
    .file || .other => false,
  };

  /// The order for a run that may be ended at any moment: photos as they are (newest first), then videos, short ones
  /// first.
  static List<LocalAsset> forShortTime(List<LocalAsset> assets) {
    final videos = [
      for (final (index, asset) in assets.indexed)
        if (asset.isVideo) (index: index, length: asset.durationMs ?? 0, asset: asset),
    ]..sort((a, b) => a.length == b.length ? a.index.compareTo(b.index) : a.length.compareTo(b.length));
    return [...assets.where((asset) => !asset.isVideo), ...videos.map((video) => video.asset)];
  }

  /// What follows a run in the background. When only its time was up, the next one goes on right away, but not after a
  /// run in which nothing got through: a file too large for one run would keep the phone busy for nothing.
  static BackgroundRun afterRun({required bool isFinished, required bool isTimeUp, required int sent}) => isFinished
      ? .done
      : isTimeUp && sent > 0
      ? .more
      : .retry;

  static BackupIssueKind kindOf({int? status, Object? error}) => switch (error) {
    FileSystemException(:final osError) => osError?.errorCode == 28 ? .phoneStorage : .file,
    TimeoutException() || SocketException() || HttpException() => .network,
    _ => switch (status) {
      0 => .network,
      DrimeException.phoneIsFull => .phoneStorage,
      413 || 422 => .file,
      final status? when status == 429 || status >= 500 => .server,
      _ => .other,
    },
  };
}
