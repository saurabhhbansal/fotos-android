import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/common/progress_dialog.dart';
import 'package:immich_mobile/services/cleanup.service.dart';

/// Removes phone copies whose photo stays in Drime, after Drime confirmed each one (see [CleanupService]). Comparing many
/// photos, or a long video, takes a while: then a dialog shows how far it is and can stop it, and nothing is removed.
Future<({int deleted, int kept})> removeFromPhone(
  BuildContext context,
  WidgetRef ref,
  List<String> localIds, {
  Map<String, String> uploaded = const {},
  bool trash = true,
  bool smallCopies = false,
}) async {
  final service = ref.read(cleanupServiceProvider);

  return runWithProgress(
    context,
    total: localIds.length,
    label: (context, count) => context.t.cleanup_comparing(count: count, total: localIds.length),
    work: (progress, isCancelled) => service.removeStoredInDrime(
      localIds,
      uploaded: uploaded,
      trash: trash,
      smallCopies: smallCopies,
      progress: (count, _) => progress(count),
      isCancelled: isCancelled,
    ),
  );
}

/// What to tell when a small copy of these photos is still on the phone; null when there is none
String? smallCopiesStay(BuildContext context, Set<String> remoteIds) =>
    remoteIds.isEmpty ? null : context.t.small_copies_stay(count: remoteIds.length);
