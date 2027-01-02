import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';

/// How many proposals of AI assistants wait for the person
final waitingProposalsProvider = Provider<int>((ref) {
  void changed() => ref.invalidateSelf();
  DrimeService.waitingProposals.addListener(changed);
  ref.onDispose(() => DrimeService.waitingProposals.removeListener(changed));
  return DrimeService.waitingProposals.value;
});

/// Whether AI assistants have a server to reach the library through
final agentsConnectedProvider = FutureProvider.autoDispose(
  (ref) async => (await DrimeService.instance.agents())['link'] != null,
);
