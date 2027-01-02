import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/hide_finisher.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/hide_finisher.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

/// Above the locked folder: how many of its photos are still in the phone's gallery, why, and "Try Again". Takes no space
/// when there are none.
class HiddenOnPhoneBanner extends ConsumerWidget {
  const HiddenOnPhoneBanner({super.key});

  String _reason(BuildContext context, HideTrouble trouble) => switch (trouble) {
    .notTried => context.t.hidden_trouble_not_tried,
    .refused => context.t.hidden_trouble_refused,
    .offline => context.t.hidden_trouble_offline,
    .wifi => context.t.hidden_trouble_wifi,
    .upload => context.t.hidden_trouble_upload,
    .unconfirmed => context.t.hidden_trouble_unconfirmed,
    .copy => context.t.hidden_trouble_copy,
    .picture => context.t.hidden_trouble_picture,
    .cloud => context.t.hidden_trouble_cloud,
  };

  Future<void> _tryAgain(HideFinisher finisher) async {
    try {
      await finisher.tryAgain();
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to take hidden photos off the phone');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final finisher = ref.watch(hideFinisherProvider).value;
    if (finisher == null || finisher.count == 0) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverToBoxAdapter(
      child: Card.filled(
        color: context.colorScheme.secondaryContainer,
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: .start,
            children: [
              Text(context.t.hidden_still_here(count: finisher.count), style: context.textTheme.titleSmall),
              const SizedBox(height: 4),
              for (final (:trouble, :count) in finisher.reasons)
                Text('${_reason(context, trouble)} ($count)', style: context.textTheme.bodyMedium),
              const SizedBox(height: 4),
              Text(context.t.hidden_still_here_description, style: context.textTheme.bodySmall),
              if (finisher.isRunning)
                const Padding(padding: EdgeInsets.fromLTRB(0, 16, 0, 12), child: LinearProgressIndicator())
              else
                Align(
                  alignment: .centerRight,
                  child: TextButton(onPressed: () => unawaited(_tryAgain(finisher)), child: Text(context.t.retry)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
