import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/save_shared.service.dart';
import 'package:immich_mobile/widgets/common/progress_snack_bar.dart';

/// Makes photos of a shared album own ones, and says what came of it.
Future<void> saveSharedPhotos(BuildContext context, WidgetRef ref, List<RemoteAsset> photos) =>
    _save(context, ref, photos.length, (service, user, progress) => service.save(user, photos, progress: progress));

/// The same with a file that another app shows here
Future<void> saveViewedFile(BuildContext context, WidgetRef ref, ViewedFile file) =>
    _save(context, ref, 1, (service, user, _) => service.saveViewed(user, file));

Future<void> _save(
  BuildContext context,
  WidgetRef ref,
  int total,
  Future<SavedShared> Function(SaveSharedService service, String user, void Function(int done) progress) work,
) async {
  final user = ref.read(currentUserProvider);
  if (user == null || total == 0) {
    return;
  }
  final t = context.t;
  final toast = ref.read(toastServiceProvider);
  final sync = ref.read(backgroundSyncProvider);
  final service = ref.read(saveSharedServiceProvider);
  final (:saved, :already, :failed) = await withProgressBar(
    ScaffoldMessenger.maybeOf(context),
    text: (done) => t.saving_to_library(number: done + 1, total: total),
    work: (progress) => work(service, user.id, progress),
  );
  if (failed > 0) {
    toast.error(
      [
        t.saved_to_library_of(done: saved, total: total),
        if (already > 0) t.saved_to_library_already(count: already),
      ].join(' '),
    );
  } else {
    toast.success(
      [
        if (saved > 0) t.saved_to_library(count: saved),
        if (already > 0) t.saved_to_library_already(count: already),
      ].join('. '),
    );
  }
  if (saved > 0) {
    unawaited(sync.syncLocal().then((_) => sync.hashAssets()));
  }
}
