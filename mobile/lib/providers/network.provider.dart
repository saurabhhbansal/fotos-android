import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/backup/phone_watch.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';

/// Whether the phone has no network at all, as Android tells the open app
final isOfflineProvider = FutureProvider.autoDispose<bool>((ref) async {
  final changes = ref
      .watch(phoneWatchProvider)
      .changes
      .where((change) => change == PhoneChange.network)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(changes.cancel);
  return (await ref.watch(connectivityApiProvider).getCapabilities()).isEmpty;
});
