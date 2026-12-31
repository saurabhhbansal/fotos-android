import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/tips.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';

/// Tips to the developer (`TipPage` of the iPhone app)
class TipsPage extends ConsumerWidget {
  const TipsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    final tips = ref.watch(tipsProvider);
    return PopScope(
      onPopInvokedWithResult: (_, _) => ref.read(tipsProvider.notifier).forgetMessage(),
      child: Scaffold(
        appBar: AppBar(title: Text(t.tips)),
        body: ListView(
          padding: const EdgeInsets.symmetric(vertical: 24),
          children: [
            const ExcludeSemantics(child: Icon(Icons.favorite_rounded, size: 48, color: Colors.pink)),
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 12, 32, 16),
              child: Text(t.tips_text, textAlign: TextAlign.center, style: context.textTheme.bodyLarge),
            ),
            for (final tip in tips.products)
              ListTile(
                key: ValueKey(tip.id),
                enabled: tips.buying == null,
                title: Text(tip.name),
                trailing: tips.buying == tip.id
                    ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(tip.price, style: context.textTheme.bodyLarge?.copyWith(color: context.primaryColor)),
                onTap: () => unawaited(ref.read(tipsProvider.notifier).buy(tip)),
              ),
            if (tips.message case final message?)
              ListTile(
                leading: Icon(switch (message) {
                  TipMessage.thanks => Icons.check_circle_rounded,
                  TipMessage.waiting => Icons.schedule_rounded,
                  TipMessage.failed => Icons.error_outline_rounded,
                }, color: message == TipMessage.thanks ? Colors.green : null),
                title: Text(switch (message) {
                  TipMessage.thanks => t.tips_thanks,
                  TipMessage.waiting => t.tips_waiting,
                  TipMessage.failed => t.tips_failed,
                }),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Text(
                t.tips_note,
                style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
