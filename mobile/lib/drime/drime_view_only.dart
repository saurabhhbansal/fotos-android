import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:logging/logging.dart';

/// Whether this phone only shows the photos in Drime because another phone looks after them. [DrimeService]'s server
/// refuses every change then; the app hides what would make one.
class ViewOnlyNotifier extends Notifier<bool> {
  static final _log = Logger('ViewOnly');

  @override
  bool build() {
    if (DrimeService.isRunning) {
      unawaited(refresh());
    }
    return false;
  }

  Future<void> refresh() async {
    try {
      state = (await DrimeService.instance.call('state'))['viewOnly'] == true;
    } catch (error, stack) {
      _log.warning('Could not read the mode', error, stack);
    }
  }

  Future<void> set(bool viewOnly) async {
    if (viewOnly) {
      // Nothing may start to send photos on its own
      await ref.read(settingsProvider).write(.backupEnabled, false);
    }
    await DrimeService.instance.call('mode', {'viewOnly': viewOnly});
    state = viewOnly;
  }
}

final viewOnlyProvider = NotifierProvider<ViewOnlyNotifier, bool>(ViewOnlyNotifier.new);

/// Says why nothing can be changed here, with the way out. Takes no space otherwise.
class ViewOnlyNotice extends ConsumerWidget {
  const ViewOnlyNotice({super.key});

  Future<void> _end(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: context.t.view_only_end_title,
        content: context.t.view_only_end_description,
        ok: context.t.confirm,
      ),
    );
    if (confirmed != true) {
      return;
    }
    try {
      await ref.read(viewOnlyProvider.notifier).set(false);
      if (context.mounted) {
        unawaited(context.pushRoute(const BackupConsentRoute()));
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to leave view-only mode');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(viewOnlyProvider)) {
      return const SizedBox.shrink();
    }
    return Card.filled(
      color: context.colorScheme.secondaryContainer,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Text(context.t.view_only_title, style: context.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(context.t.view_only_description, style: context.textTheme.bodySmall),
            Align(
              alignment: .centerRight,
              child: TextButton(onPressed: () => unawaited(_end(context, ref)), child: Text(context.t.view_only_end)),
            ),
          ],
        ),
      ),
    );
  }
}
