import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/presentation/widgets/album/save_shared.dart';
import 'package:immich_mobile/presentation/widgets/common/progress_dialog.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

final _stateProvider = Provider.family.autoDispose<List<RemoteAsset>?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source));
  // (as on the iPhone, a photo in the locked folder does not go into the gallery, where every app would see it)
  final remote = assets.remote().where((asset) => !asset.isLocked).toList(growable: false);
  return remote.isEmpty ? null : remote;
}, dependencies: [assetsActionProvider]);

class DownloadAction extends AssetActionBuilder {
  const DownloadAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final assets = ref.watch(_stateProvider(source));
    if (assets == null) {
      return null;
    }

    if (assets.every((asset) => asset.checksum?.startsWith(SharedAlbums.copyMark) ?? false)) {
      return .new(
        icon: Icons.download,
        label: context.t.save_to_library,
        onAction: () => saveSharedPhotos(context, ref, assets),
      );
    }

    return .new(icon: Icons.download, label: context.t.download, onAction: () => _download(context, ref, assets));
  }

  /// The unchanged originals into the phone's photos, as "Restore Originals" brings them back; an edit made in the app
  /// comes as a picture of its own beside it.
  Future<void> _download(BuildContext context, WidgetRef ref, List<RemoteAsset> assets) async {
    final t = context.t;
    final toast = ref.read(toastServiceProvider);
    final backgroundSync = ref.read(backgroundSyncProvider);
    final away = {
      for (final asset in assets)
        if (asset.isRemoteOnly) asset.id,
    };
    if (away.isEmpty) {
      return;
    }

    try {
      final restore = await ref.read(restoreProvider.future);
      if (restore == null || !context.mounted) {
        return;
      }
      final (:saved, :failed, :isShort) = await runWithProgress(
        context,
        total: away.length,
        label: (context, done) => context.t.download_progress(count: done, total: away.length),
        work: (progress, isCancelled) =>
            restore.bring(away, progress: (done, _) => progress(done), isCancelled: isCancelled),
      );
      if (isShort) {
        toast.error(t.download_no_space);
      } else if (failed > 0) {
        toast.error(t.download_some_failed(count: failed));
      } else if (saved > 0) {
        toast.success(t.download_saved(count: saved));
      }

      if (saved > 0) {
        unawaited(backgroundSync.syncLocal().then((_) => backgroundSync.hashAssets()));
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to download the assets");
    }
  }
}
