import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';
import 'package:immich_mobile/domain/services/sync_linked_album.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/search_field.dart';
import 'package:logging/logging.dart';

extension BackupScopeSummary on BackupScope {
  /// In a few words, for a row
  String summary(Translations t) {
    final names = [
      for (final folder in picks)
        if (folder.name.isNotEmpty) folder.name,
    ];
    final list = names.length == picks.length && names.length <= 2
        ? names.join(' & ')
        : t.backup_scope_folders(count: picks.length);
    if (only) {
      return picks.isEmpty ? t.backup_scope_nothing : t.backup_scope_only(folders: list);
    }
    return picks.isEmpty ? t.backup_scope_all : t.backup_scope_except(folders: list);
  }
}

/// Chooses what is backed up. Nothing changes before Done: a look at "All photos" must not start to send everything.
@RoutePage()
class BackupAlbumSelectionPage extends ConsumerStatefulWidget {
  const BackupAlbumSelectionPage({super.key});

  @override
  ConsumerState<BackupAlbumSelectionPage> createState() => _BackupAlbumSelectionPageState();
}

class _BackupAlbumSelectionPageState extends ConsumerState<BackupAlbumSelectionPage> {
  late BackupScope _scope = ref.read(backupScopeProvider);
  String _search = '';
  bool _isSearching = false;
  bool _isLoading = true;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final albums = ref.read(backupAlbumProvider.notifier);
    // on a phone that was just set up, the folders were not read yet
    await albums.getAll();
    if (mounted && ref.read(backupAlbumProvider).isEmpty) {
      await ref.read(backgroundSyncProvider).syncLocal(full: true);
      await albums.getAll();
    }
    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _done() async {
    if (_isSaving) {
      return;
    }
    setState(() => _isSaving = true);
    final hasChanged = _scope != ref.read(backupScopeProvider) || ref.read(appConfigProvider).backup.scope == null;
    final albums = ref.read(backupAlbumProvider.notifier);
    try {
      if (hasChanged) {
        await albums.choose(_scope);
        await _apply();
      }
    } catch (error, stack) {
      Logger('BackupAlbumSelectionPage').severe('Could not apply the choice of folders', error, stack);
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _apply() async {
    final user = ref.read(currentUserProvider);
    if (!mounted || user == null) {
      return;
    }
    final config = ref.read(appConfigProvider).backup;
    final backup = ref.read(backupProvider.notifier);
    final sync = ref.read(backgroundSyncProvider);
    final phone = ref.read(nativeSyncApiProvider);
    if (config.syncAlbums) {
      final selected = ref.read(backupAlbumProvider).where((a) => a.backupSelection == BackupSelection.selected);
      await ref.read(syncLinkedAlbumServiceProvider).manageLinkedAlbums(selected.toList(), user.id);
    }
    await backup.getBackupStatus(user.id);
    // Waits for hashing to be cancelled before starting a new one
    unawaited(phone.cancelHashing().whenComplete(sync.hashAssets));
    if (config.enabled) {
      backup.stopForegroundBackup(reason: 'other folders were chosen');
      unawaited(sync.syncRemote().then((isSynced) => isSynced ? backup.startForegroundBackup(user.id) : null));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final albums = ref.watch(backupAlbumProvider);
    final folders = [for (final album in albums) (id: album.id, name: album.name)];
    final selections = _scope.selections(folders);
    final total = albums.fold(0, (sum, album) => sum + album.assetCount);
    final count = albums
        .where((album) => selections[album.id] == BackupSelection.selected)
        .fold(0, (sum, album) => sum + album.assetCount);
    final shown = [
      for (final album in albums)
        if (album.name.toLowerCase().contains(_search.toLowerCase())) album,
    ];

    Widget way(String title, String detail, {required bool only}) => ListTile(
      title: Text(title),
      subtitle: Text(detail),
      selected: _scope.only == only,
      trailing: _scope.only == only ? const Icon(Icons.check_rounded) : null,
      onTap: () => setState(() => _scope = _scope.copyWith(only: only)),
    );

    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        leading: IconButton(
          onPressed: () => unawaited(context.maybePop()),
          icon: const Icon(Icons.close_rounded),
          tooltip: t.cancel,
        ),
        title: _isSearching
            ? SearchField(
                hintText: t.search_albums,
                autofocus: true,
                onChanged: (value) => setState(() => _search = value.trim()),
              )
            : Text(t.backup_scope_title),
        actions: [
          IconButton(
            icon: Icon(_isSearching ? Icons.search_off_rounded : Icons.search_rounded),
            tooltip: t.search_albums,
            onPressed: () => setState(() {
              _isSearching = !_isSearching;
              _search = '';
            }),
          ),
          TextButton(onPressed: _isLoading || _isSaving ? null : () => unawaited(_done()), child: Text(t.done)),
        ],
      ),
      body: _isLoading || _isSaving
          ? const Center(child: CircularProgressIndicator())
          : ListView.builder(
              itemCount: shown.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: .start,
                    children: [
                      way(t.backup_scope_way_all, t.backup_scope_way_all_detail, only: false),
                      way(t.backup_scope_way_only, t.backup_scope_way_only_detail, only: true),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        child: Text(
                          _scope.isEmpty ? t.backup_scope_empty : t.backup_scope_count(count: count, total: total),
                          style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                        child: Text(
                          _scope.only ? t.backup_scope_choose : t.backup_scope_leave_out,
                          style: context.textTheme.titleSmall?.copyWith(color: context.primaryColor),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(
                          _scope.only ? t.backup_scope_choose_hint : t.backup_scope_leave_out_hint,
                          style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
                        ),
                      ),
                    ],
                  );
                }
                final album = shown[index - 1];
                final folder = (id: album.id, name: album.name);
                final isPicked = _scope.only
                    ? selections[album.id] == BackupSelection.selected
                    : _scope.isPicked(folder, folders);
                return CheckboxListTile(
                  key: ValueKey(album.id),
                  value: isPicked,
                  controlAffinity: .leading,
                  title: Text(album.name),
                  subtitle: Text(t.items_count(count: album.assetCount)),
                  secondary: IconButton(
                    onPressed: () => unawaited(context.pushRoute(LocalTimelineRoute(album: album))),
                    icon: Icon(Icons.image_outlined, color: context.primaryColor),
                  ),
                  onChanged: (value) => setState(() => _scope = _scope.pick(folder, value == true, folders)),
                );
              },
            ),
    );
  }
}
