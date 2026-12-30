import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:logging/logging.dart';

/// Whether Drime has ended the sign-in of this phone. Everything stays as it is then, but only signing in again lets the
/// backup go on. Until then there is no work in the background: it could only fail, each time anew.
class ReconnectNotifier extends Notifier<bool> {
  static final _log = Logger('Reconnect');

  /// What the phone was told last about working in the background
  bool? _isWorking;

  @override
  bool build() => false;

  Future<void> refresh() async {
    var needs = false;
    try {
      needs = (await DrimeService.instance.call('state'))['needsReconnect'] == true;
    } catch (error, stack) {
      _log.warning('Could not read the state of the sign-in', error, stack);
      if (_isWorking != null) {
        return;
      }
    }
    state = needs;
    if (_isWorking == !needs) {
      return;
    }
    _isWorking = !needs;
    final worker = ref.read(backgroundWorkerFgServiceProvider);
    if (needs) {
      await worker.disable();
    } else {
      await worker.enable();
    }
  }
}

final reconnectProvider = NotifierProvider<ReconnectNotifier, bool>(ReconnectNotifier.new);

/// Says that Drime wants a new sign-in, with the way there. Takes no space otherwise.
class ReconnectCard extends ConsumerWidget {
  const ReconnectCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(reconnectProvider)) {
      return const SizedBox.shrink();
    }
    return Card.filled(
      color: context.colorScheme.errorContainer,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Text(
              context.t.reconnect_drime,
              style: context.textTheme.titleSmall?.copyWith(color: context.colorScheme.onErrorContainer),
            ),
            const SizedBox(height: 4),
            Text(
              context.t.reconnect_drime_description,
              style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onErrorContainer),
            ),
            Align(
              alignment: .centerRight,
              child: FilledButton(
                onPressed: () => unawaited(context.pushRoute(const ReconnectRoute())),
                child: Text(context.t.reconnect_drime_button),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
