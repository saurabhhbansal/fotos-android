import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/sync_linked_album.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/cancel.provider.dart';
import 'package:logging/logging.dart';

Future<void> syncLinkedAlbumsIsolated(ProviderContainer ref) async {
  final user = Store.tryGet(StoreKey.currentUser);
  if (user == null) {
    Logger("SyncLinkedAlbum").warning("No user logged in, skipping linked album sync");
    return;
  }
  final service = ref.read(syncLinkedAlbumServiceProvider);
  final cancellation = ref.read(cancellationProvider);
  await service.fulfilWishes(user.id, cancellation: cancellation);
  await ref.read(assetServiceProvider).sendWaitingCaptions(user.id);
  if (SettingsRepository.instance.appConfig.backup.syncAlbums) {
    await service.syncLinkedAlbums(user.id, cancellation: cancellation);
  }
}
