import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/backup/photo_access.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/widgets/common/photos_consent.dart';

/// Says when Android lets the app see no photos of the phone, or only some, with the way to change that. Takes no space
/// otherwise.
class PhotoAccessCard extends ConsumerWidget {
  const PhotoAccessCard({super.key});

  Future<void> _allow(BuildContext context, WidgetRef ref) async {
    final navigator = Navigator.of(context);
    final permission = ref.read(galleryPermissionNotifier.notifier);
    final settings = ref.read(permissionRepositoryProvider);
    final sync = ref.read(backgroundSyncProvider);
    final albums = ref.read(backupAlbumProvider.notifier);
    final backup = ref.read(backupProvider.notifier);
    final isEnabled = ref.read(appConfigProvider).backup.enabled;
    final user = ref.read(currentUserProvider);

    final access = ref.read(galleryPermissionNotifier);
    if (access.hasAccess) {
      // (some photos, to choose more)
      await permission.requestGalleryPermission();
    } else if (!(await askForPhotos(navigator, permission)).hasAccess) {
      // Android shows its question only a few times, then nothing comes of asking
      if (!(Store.tryGet(StoreKey.photosNotNow) ?? false)) {
        await settings.openSettings();
      }
      return;
    }
    // (coming back from the settings, the app reads the photos anyway)
    await sync.syncLocal(full: true);
    await albums.getAll();
    if (user != null) {
      await backup.getBackupStatus(user.id);
      if (isEnabled) {
        unawaited(backup.startForegroundBackup(user.id));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(galleryPermissionNotifier);
    if (access == .granted) {
      return const SizedBox.shrink();
    }
    final t = context.t;
    final isUnsure = ref.watch(isScopeUnsureProvider).valueOrNull ?? false;
    return Card.filled(
      color: context.colorScheme.errorContainer,
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Text(
              access.hasAccess ? t.photo_access_some : t.photo_access_none,
              style: context.textTheme.titleSmall?.copyWith(color: context.colorScheme.onErrorContainer),
            ),
            const SizedBox(height: 4),
            Text(
              !access.hasAccess
                  ? t.photo_access_none_description
                  : isUnsure
                  ? t.photo_access_unsure_description
                  : t.photo_access_some_description,
              style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onErrorContainer),
            ),
            OverflowBar(
              alignment: .end,
              spacing: 8,
              children: [
                if (access.hasAccess)
                  TextButton(onPressed: () => unawaited(_allow(context, ref)), child: Text(t.photo_access_choose)),
                FilledButton(
                  onPressed: () => unawaited(
                    access.hasAccess ? ref.read(permissionRepositoryProvider).openSettings() : _allow(context, ref),
                  ),
                  child: Text(t.photo_access_allow),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
