import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/backup/backup_album_selection.page.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/backup/photo_access.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/backup/photo_access_card.dart';
import 'package:logging/logging.dart';

/// Asked once after the first sign-in instead of sending photos unasked, or leaving somebody to believe that they are
/// backed up. It waits for an answer, also when the app was closed in between.
@RoutePage()
class BackupConsentPage extends ConsumerStatefulWidget {
  const BackupConsentPage({super.key});

  @override
  ConsumerState<BackupConsentPage> createState() => _BackupConsentPageState();
}

class _BackupConsentPageState extends ConsumerState<BackupConsentPage> {
  bool _isRead = false;
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final albums = ref.read(backupAlbumProvider.notifier);
    await ref.read(backgroundSyncProvider).syncLocal(full: true);
    await albums.getAll();
    if (mounted) {
      setState(() => _isRead = true);
    }
  }

  Future<void> _answer({required bool isYes}) async {
    if (_isBusy) {
      return;
    }
    setState(() => _isBusy = true);
    final settings = ref.read(settingsProvider);
    final sync = ref.read(backgroundSyncProvider);
    final backup = ref.read(backupProvider.notifier);
    final user = ref.read(currentUserProvider);
    try {
      // also without backup: the photos of the phone are shown together with those in Drime
      await ref.read(backupAlbumProvider.notifier).ensureChoice();
      await settings.write(.backupEnabled, isYes);
      await settings.write(.backupDecided, true);
    } catch (error, stack) {
      Logger('BackupConsentPage').severe('Could not keep the answer', error, stack);
      if (mounted) {
        setState(() => _isBusy = false);
      }
      return;
    }
    unawaited(
      sync.syncRemote().then((isSynced) async {
        if (isYes && isSynced && user != null) {
          await backup.startForegroundBackup(user.id, isAsked: true);
        }
        await sync.hashAssets();
      }),
    );
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final scope = ref.watch(backupScopeProvider);
    final albums = ref.watch(backupAlbumProvider);
    final folder = ref.watch(backupFolderProvider).valueOrNull ?? 'Camera uploads';
    final hasAccess = ref.watch(galleryPermissionNotifier).hasAccess;
    final selections = scope.selections([for (final album in albums) (id: album.id, name: album.name)]);
    final total = albums.fold(0, (sum, album) => sum + album.assetCount);
    final count = albums
        .where((album) => selections[album.id] == BackupSelection.selected)
        .fold(0, (sum, album) => sum + album.assetCount);
    final quiet = context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceVariant);

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: .stretch,
                  spacing: 12,
                  children: [
                    Icon(Icons.cloud_upload_outlined, size: 56, color: context.primaryColor),
                    Text(
                      t.backup_consent_title,
                      textAlign: .center,
                      style: context.textTheme.headlineSmall?.copyWith(fontWeight: .bold),
                    ),
                    Text(t.backup_consent_folder, textAlign: .center, style: quiet),
                    Text(folder, textAlign: .center, style: context.textTheme.titleMedium),
                    if (hasAccess && !_isRead)
                      const Center(child: SizedBox.square(dimension: 24, child: CircularProgressIndicator()))
                    else if (hasAccess)
                      Text(
                        t.backup_scope_count(count: count, total: total),
                        textAlign: .center,
                        style: quiet,
                      ),
                    const PhotoAccessCard(),
                    Text(scope.summary(t), textAlign: .center, style: context.textTheme.titleSmall),
                    TextButton(
                      onPressed: _isBusy ? null : () => unawaited(context.pushRoute(const BackupAlbumSelectionRoute())),
                      child: Text(t.backup_consent_choose),
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      onPressed: _isBusy ? null : () => unawaited(_answer(isYes: true)),
                      child: Text(t.backup_consent_yes),
                    ),
                    TextButton(
                      onPressed: _isBusy ? null : () => unawaited(_answer(isYes: false)),
                      child: Text(t.backup_consent_no),
                    ),
                    Text(
                      t.backup_consent_hint,
                      textAlign: .center,
                      style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
