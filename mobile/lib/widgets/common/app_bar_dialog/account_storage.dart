import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/drime_sign_in.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/account.provider.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:url_launcher/url_launcher.dart';

/// Where access tokens are made and deleted
final _tokenPage = Uri.parse('https://app.drime.cloud/account-settings#developers');

/// Drime's storage on the account page: what the photos take, what else is there and what is free. A sign-in that may not
/// ask for the storage, or uses an access token, can be replaced here. The same account is needed, and everything on the
/// phone stays.
class AccountStorageSection extends HookConsumerWidget {
  const AccountStorageSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // what was there stays on screen while it is asked again
    final storage = ref.watch(accountStorageProvider).valueOrNull;
    final isBusy = useState(false);
    final problem = useState<String?>(null);

    Future<void> signInAgain({required bool wasToken}) async {
      isBusy.value = true;
      problem.value = null;
      // the account page may be closed by the time Drime's page is done with
      final navigator = Navigator.of(context, rootNavigator: true);
      final notAllowed = context.t.account_storage_not_allowed;
      try {
        await signInWithDrime(DrimeService.instance, isEmpty: false);
        final now = await ref.refresh(accountStorageProvider.future);
        await ref.read(reconnectProvider.notifier).refresh();
        unawaited(ref.read(backgroundSyncProvider).syncRemote());
        if (wasToken && navigator.mounted) {
          await showDialog<void>(context: navigator.context, builder: (_) => const _TokenReplaced());
        } else if (!now.mayReadStorage && context.mounted) {
          problem.value = notAllowed;
        }
      } on PlatformException catch (error) {
        // the person closed the page
        if (error.code != 'CANCELED' && context.mounted) {
          problem.value = error.message;
        }
      } on DrimeException catch (error) {
        if (context.mounted) {
          problem.value = error.message;
        }
      }
      if (context.mounted) {
        isBusy.value = false;
      }
    }

    final small = context.textTheme.bodySmall;
    final used = storage?.used;
    final total = storage?.total;
    final photos = storage?.photoBytes;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(context.t.backup_controller_page_server_storage, style: context.textTheme.labelLarge),
          if (used != null && total != null && total > 0) ...[
            _SpaceBar(photos: min(photos ?? 0, used), used: used, total: total),
            Text(
              context.t.backup_controller_page_storage_format(used: formatBytes(used), total: formatBytes(total)),
              style: small,
            ),
            if (photos != null)
              Text(
                [
                  context.t.account_storage_photos(space: formatBytes(min(photos, used))),
                  context.t.account_storage_other(space: formatBytes(max(used - photos, 0))),
                  context.t.account_storage_free(space: formatBytes(max(total - used, 0))),
                ].join(' · '),
                style: small,
              ),
          ] else
            Text(context.t.account_photos_in_drime(space: photos == null ? '–' : formatBytes(photos)), style: small),
          if (storage != null && !storage.mayReadStorage)
            TextButton(
              onPressed: isBusy.value ? null : () => unawaited(signInAgain(wasToken: false)),
              child: Text(context.t.account_storage_show_all),
            ),
          if (storage != null && storage.isToken) ...[
            Text(context.t.account_token_change_description, style: small),
            TextButton(
              onPressed: isBusy.value ? null : () => unawaited(signInAgain(wasToken: true)),
              child: Text(context.t.account_token_change),
            ),
          ],
          if (isBusy.value) const LinearProgressIndicator(),
          if (problem.value case final problem?)
            Semantics(
              liveRegion: true,
              child: Text(problem, style: small?.copyWith(color: context.colorScheme.error)),
            ),
        ],
      ),
    );
  }
}

/// The photos first, then the other files, then what is free
class _SpaceBar extends StatelessWidget {
  final int photos;
  final int used;
  final int total;

  const _SpaceBar({required this.photos, required this.used, required this.total});

  @override
  Widget build(BuildContext context) {
    Widget part(int bytes, Color color) => FractionallySizedBox(
      widthFactor: (bytes / total).clamp(0.0, 1.0),
      child: ColoredBox(color: color),
    );

    return ExcludeSemantics(
      // the sizes are said by the lines below
      child: ClipRRect(
        borderRadius: const BorderRadius.all(Radius.circular(10)),
        child: SizedBox(
          height: 10,
          child: Stack(
            alignment: AlignmentDirectional.centerStart,
            fit: StackFit.expand,
            children: [
              ColoredBox(color: context.colorScheme.surfaceContainerHighest),
              Align(alignment: AlignmentDirectional.centerStart, child: part(used, context.colorScheme.outline)),
              Align(alignment: AlignmentDirectional.centerStart, child: part(photos, context.primaryColor)),
            ],
          ),
        ),
      ),
    );
  }
}

class _TokenReplaced extends StatelessWidget {
  const _TokenReplaced();

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: Text(context.t.account_token_replaced),
    actions: [
      TextButton(
        onPressed: () => unawaited(launchUrl(_tokenPage, mode: LaunchMode.externalApplication)),
        child: Text(context.t.account_token_delete),
      ),
      TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.ok)),
    ],
  );
}
