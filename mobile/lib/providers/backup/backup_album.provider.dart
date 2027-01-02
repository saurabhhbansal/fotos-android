import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';

/// The folders of this phone, the ones with the most photos first
final backupAlbumProvider = StateNotifierProvider<BackupAlbumNotifier, List<LocalAlbum>>(
  (ref) => BackupAlbumNotifier(ref.watch(driftProvider).localAlbumRepository, ref),
);

/// What the person wants backed up. Until somebody chose, that is everything.
final backupScopeProvider = Provider<BackupScope>(
  (ref) =>
      BackupScope.read(ref.watch(appConfigProvider.select((config) => config.backup.scope))) ??
      BackupScope.ofFolders(ref.watch(backupAlbumProvider), isEnabled: false) ??
      const BackupScope(),
);

/// How many photos of which kinds are in each folder, to count what a choice means
final backupKindsProvider = FutureProvider.autoDispose((ref) {
  ref.watch(backupAlbumProvider);
  return ref.watch(driftProvider).backupRepository.countKinds();
});

typedef KindCounts = List<({String folder, Set<BackupKind> kinds, int count})>;

extension BackupScopeCount on BackupScope {
  /// How many of the photos on this phone belong to the backup
  ({int count, int total}) count(KindCounts photos, Iterable<LocalAlbum> folders) {
    final selections = this.selections([
      for (final folder in folders) (id: folder.id, name: folder.name),
    ], empty: folders.gone);
    var (count, total) = (0, 0);
    for (final group in photos) {
      total += group.count;
      if (holds(selections[group.folder], group.kinds)) {
        count += group.count;
      }
    }
    return (count: count, total: total);
  }
}

extension GoneFolders on Iterable<LocalAlbum> {
  /// Android has no empty folders of photos: these are only listed because they were chosen.
  Set<String> get gone => {
    for (final folder in this)
      if (folder.assetCount == 0) folder.id,
  };
}

class BackupAlbumNotifier extends StateNotifier<List<LocalAlbum>> {
  BackupAlbumNotifier(this._repository, this._ref) : super([]) {
    unawaited(getAll());
  }

  final LocalAlbumRepository _repository;
  final Ref _ref;

  Future<void> getAll() async {
    final albums = await _repository.getAll(sortBy: {SortLocalAlbumsBy.assetCount});
    if (mounted) {
      state = albums;
    }
  }

  Future<void> choose(BackupScope scope) async {
    await _ref.read(settingsProvider).write(.backupScope, scope.write());
    await _repository.applyBackupScope();
    await getAll();
  }

  /// Before the backup is switched on: without a choice that means everything.
  Future<void> ensureChoice() async {
    if (_ref.read(settingsProvider).appConfig.backup.scope == null) {
      await getAll();
      await choose(_ref.read(backupScopeProvider));
    }
  }
}
