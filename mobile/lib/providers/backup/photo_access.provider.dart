import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

/// Whether the app may see only some photos and a folder to leave out is not among them: nobody knows then what lies in
/// it, so nothing is sent.
final scopeCheckProvider = Provider<Future<bool> Function()>((ref) {
  final permission = ref.watch(galleryPermissionServiceProvider);
  final repository = ref.watch(driftProvider).localAlbumRepository;
  return () async {
    final scope = BackupScope.read(SettingsRepository.instance.appConfig.backup.scope);
    if (scope == null || scope.only || scope.leftOut.isEmpty || await permission.galleryStatus() != .limited) {
      return false;
    }
    return scope.misses([
      for (final album in await repository.getAll())
        if (album.assetCount > 0) (id: album.id, name: album.name),
    ]);
  };
});

final isScopeUnsureProvider = FutureProvider.autoDispose<bool>((ref) {
  ref
    ..watch(galleryPermissionNotifier)
    ..watch(backupScopeProvider)
    ..watch(backupAlbumProvider);
  return ref.watch(scopeCheckProvider)();
});

/// Where in Drime the photos of this phone go
final backupFolderProvider = FutureProvider<String>(
  (ref) async => (await DrimeService.instance.call('state'))['folder'] as String? ?? 'Camera uploads',
);
