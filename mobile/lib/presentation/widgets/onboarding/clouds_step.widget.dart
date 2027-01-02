import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/cloud/cloud_list.widget.dart';
import 'package:immich_mobile/presentation/widgets/onboarding/enter_library.dart';
import 'package:immich_mobile/presentation/widgets/setup/setup_page.widget.dart';
import 'package:immich_mobile/providers/infrastructure/cloud.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/share_inbox.dart';

/// Connect a cloud, then go on into the library
class CloudsStep extends ConsumerWidget {
  const CloudsStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    final account = ref.watch(cloudAccountProvider);
    final needsSignIn = account != null && ref.watch(reconnectProvider);
    final waiting = ref.watch(waitingSharesProvider);
    return SetupPage(
      picture: const SetupSymbol(Icons.cloud_upload_outlined),
      title: t.cloud_choose_title,
      message: t.cloud_choose_message,
      answers: [
        SetupAnswer(label: t.next, onPressed: account == null ? null : () => enterLibrary(context.router.root)),
      ],
      children: [
        CloudList(
          account: account,
          needsSignIn: needsSignIn,
          onOpen: (_) => unawaited(
            context.pushRoute(switch (account) {
              null => const ConnectDrimeRoute(),
              _ => const DrimeAccountRoute(),
            }),
          ),
        ),
        if (waiting > 0)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              t.shared_files_for_sign_in(count: waiting),
              textAlign: TextAlign.center,
              style: context.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
