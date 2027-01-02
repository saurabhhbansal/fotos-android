import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/optimize_storage.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/bytes_units.dart';

enum _Later { tomorrow, nextWeek, turnOff }

/// "Free up 2 GB" above the library, once enough photos are ready. Takes no space otherwise.
class OptimizeCard extends ConsumerWidget {
  const OptimizeCard({super.key});

  Future<void> _later(WidgetRef ref, _Later choice) async {
    final optimize = ref.read(optimizeStorageProvider);
    switch (choice) {
      case .tomorrow:
        await optimize.later(const Duration(days: 1));
      case .nextWeek:
        await optimize.later(const Duration(days: 7));
      case .turnOff:
        await ref.read(settingsProvider).write(.cleanupOptimize, false);
        await optimize.clear();
    }
    ref.invalidate(optimizeOfferProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offer = ref.watch(optimizeOfferProvider).valueOrNull;
    if (offer == null) {
      return const SizedBox.shrink();
    }
    return Card.filled(
      color: context.colorScheme.secondaryContainer,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: ListTile(
        contentPadding: const EdgeInsets.only(left: 16, right: 4),
        title: Text(context.t.optimize_card_title(space: formatBytes(offer.bytes))),
        subtitle: Text(context.t.optimize_card_body(count: offer.count)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(
              onPressed: () => unawaited(
                context.pushRoute(const OptimizeReviewRoute()).then((_) => ref.invalidate(optimizeOfferProvider)),
              ),
              child: Text(context.t.optimize_review),
            ),
            PopupMenuButton<_Later>(
              icon: const Icon(Icons.close),
              onSelected: (choice) => unawaited(_later(ref, choice)),
              itemBuilder: (context) => [
                PopupMenuItem(value: .tomorrow, child: Text(context.t.optimize_remind_tomorrow)),
                PopupMenuItem(value: .nextWeek, child: Text(context.t.optimize_remind_next_week)),
                PopupMenuItem(value: .turnOff, child: Text(context.t.optimize_turn_off)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
