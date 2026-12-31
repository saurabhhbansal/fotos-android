import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';

/// Asks Drime what is in the shared albums: at once when it is [force]d, else when the last answer is older than ten
/// minutes. Gives the reason when it did not work.
Future<String?> refreshSharedAlbums(WidgetRef ref, {bool force = false}) async {
  if (!DrimeService.isRunning) {
    return null;
  }
  final sync = ref.read(backgroundSyncProvider);
  final albums = ref.read(remoteAlbumProvider.notifier);
  try {
    final answer = await DrimeService.instance.call('share', {'action': 'refresh', 'force': force});
    if (answer['changed'] == true || force) {
      await sync.syncRemote();
      await albums.refresh();
    }
    return answer['problem'] as String?;
  } on DrimeException catch (error) {
    return error.message;
  }
}
