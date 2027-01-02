import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart' hide Store;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/cloud_provider.model.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/common/settings.page.dart';
import 'package:immich_mobile/presentation/widgets/cloud/cloud_list.widget.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/infrastructure/cloud.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/providers/websocket.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/sign_out_dialog.dart';
import 'package:immich_mobile/widgets/settings/delete_account_page.dart';
import 'package:immich_ui/immich_ui.dart';

/// The connection to Drime: whose it is, and the ways to end or delete it
@RoutePage()
class DrimeAccountPage extends ConsumerWidget {
  const DrimeAccountPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(CloudProvider.drime.brand!)),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          SettingListTile(
            leading: const CloudLogo(provider: CloudProvider.drime),
            title: t.account,
            subtitle: ref.watch(cloudAccountProvider) ?? t.cloud_not_connected,
          ),
          const ReconnectCard(),
          const Divider(),
          const _DisconnectTile(),
          SettingListTile(
            leading: Icon(Icons.person_remove_outlined, color: context.colorScheme.error),
            title: t.account_delete,
            onTap: () => unawaited(
              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DeleteAccountPage())),
            ),
          ),
        ],
      ),
    );
  }
}

class _DisconnectTile extends HookConsumerWidget {
  const _DisconnectTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isBusy = useState(false);

    Future<void> disconnect() async {
      // changes Drime doesn't have yet: one more try, then the person decides
      isBusy.value = true;
      final hasUnsent = await DrimeService.instance
          .hasUnsent()
          .timeout(const Duration(seconds: 8))
          .catchError((_) => false);
      final away = await ref.read(driftProvider).freedAssetRepository.countAway();
      if (!context.mounted) {
        return;
      }
      isBusy.value = false;

      final choice = await showDialog<SignOutChoice>(
        context: context,
        builder: (_) => SignOutDialog(hasUnsent: hasUnsent, originalsAway: away),
      );
      if (!context.mounted) {
        return;
      }
      switch (choice) {
        case .restore:
          unawaited(context.pushRoute(SettingsSubRoute(section: SettingSection.restore)));
        case .signOut:
          isBusy.value = true;
          final router = context.router.root;
          final socket = ref.read(websocketProvider.notifier);
          await ref.read(authProvider.notifier).logout();
          socket.disconnect();
          if (context.mounted) {
            ref.invalidate(currentUserProvider);
          }
          unawaited(router.replaceAll([const LoginRoute()]));
        case null:
      }
    }

    return SettingListTile(
      leading: Icon(Icons.link_off, color: context.colorScheme.error),
      title: context.t.cloud_disconnect,
      trailing: isBusy.value
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : null,
      onTap: isBusy.value ? null : () => unawaited(disconnect()),
    );
  }
}
