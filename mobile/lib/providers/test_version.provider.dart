import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Whether this version is still being tried out: a beta, or a build from the source. Only such a version shows the
/// tools that look inside the app (the sync jobs and counts, the log level, troubleshooting).
final isTestVersionProvider = FutureProvider<bool>(
  (_) async => kDebugMode || (await PackageInfo.fromPlatform()).version.contains('-beta.'),
);
