import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/sync.provider.dart';
import 'package:logging/logging.dart';

/// Reads the photos on this phone and in Drime once more, for somebody who thinks the app missed something. All of it
/// happens by itself as well.
class ReadLibraryAgainTile extends HookConsumerWidget {
  const ReadLibraryAgainTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isReading = useState(false);

    Future<void> read() async {
      final sync = ref.read(backgroundSyncProvider);
      final local = ref.read(localSyncServiceProvider);
      final messenger = context.scaffoldMessenger;
      final done = context.t.read_library_again_done;
      final failed = context.t.read_library_again_failed;
      isReading.value = true;
      var isRead = false;
      try {
        await local.resetFullSync();
        await sync.syncLocal(full: true);
        await sync.hashAssets();
        isRead = await sync.syncRemote();
      } catch (error, stack) {
        Logger('ReadLibraryAgain').warning('Reading the library again failed', error, stack);
      }
      messenger.showSnackBar(SnackBar(content: Text(isRead ? done : failed)));
      if (context.mounted) {
        isReading.value = false;
      }
    }

    return ListTile(
      title: Text(context.t.read_library_again, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(context.t.read_library_again_subtitle),
      leading: const Icon(Icons.refresh_rounded),
      trailing: isReading.value
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : null,
      enabled: !isReading.value,
      onTap: read,
    );
  }
}
