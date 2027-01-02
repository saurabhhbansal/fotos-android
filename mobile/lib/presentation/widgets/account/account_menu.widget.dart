import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart' hide Store;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/cloud_provider.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/common/settings.page.dart';
import 'package:immich_mobile/presentation/widgets/setup/setup_page.widget.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/account.provider.dart';
import 'package:immich_mobile/providers/infrastructure/agents.provider.dart';
import 'package:immich_mobile/providers/infrastructure/cloud.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/locale_provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/account_storage.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/app_bar_profile_info.dart';
import 'package:immich_mobile/widgets/common/immich_title_text.dart';
import 'package:url_launcher/url_launcher.dart';

/// What is behind the profile picture (`AccountSheet` of the iPhone app): who is signed in and what is in Drime on top,
/// then what the app does with the library, how it is set up, and the app itself. Every setting has one place.
class AccountMenu extends HookConsumerWidget {
  const AccountMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(localeProvider);
    final isWide = !context.isMobile;

    useEffect(() {
      unawaited(ref.read(currentUserProvider.notifier).refresh());
      unawaited(ref.read(reconnectProvider.notifier).refresh());
      if (ref.read(currentUserProvider)?.id case final user?) {
        unawaited(ref.read(backupProvider.notifier).getBackupStatus(user));
      }
      return null;
    }, []);

    void open(PageRouteInfo route) => unawaited(context.pushRoute(route));
    void openSection(SettingSection section) => open(SettingsSubRoute(section: section));

    return Dismissible(
      behavior: HitTestBehavior.translucent,
      direction: DismissDirection.down,
      onDismissed: (_) => ContextHelper(context).pop(),
      key: const Key('account_menu'),
      child: Dialog(
        clipBehavior: Clip.hardEdge,
        alignment: Alignment.topCenter,
        insetPadding: EdgeInsets.only(
          top: isWide ? 20 : 40,
          left: isWide ? 100 : 20,
          right: isWide ? 100 : 20,
          bottom: isWide ? 20 : 60,
        ),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const _TitleRow(),
              Card(
                elevation: 0,
                margin: const EdgeInsets.symmetric(vertical: 4),
                color: context.colorScheme.surface,
                child: const Column(children: [AppBarProfileInfoBox(), AccountStorageSection(), _UpdateRow()]),
              ),
              const ReconnectCard(),
              SetupCard(
                children: [
                  const _BackupRow(),
                  _MenuRow(
                    icon: SettingSection.freeUpSpace.icon,
                    title: context.t.free_up_space,
                    onTap: () => openSection(SettingSection.freeUpSpace),
                  ),
                  const _SearchRow(),
                  const _AssistantsRow(),
                ],
              ),
              SetupCard(
                children: [
                  const _CloudRow(),
                  _MenuRow(
                    icon: SettingSection.restore.icon,
                    title: context.t.restore_originals,
                    onTap: () => openSection(SettingSection.restore),
                  ),
                  _MenuRow(
                    icon: Icons.settings_outlined,
                    title: context.t.settings,
                    onTap: () => open(const SettingsRoute()),
                  ),
                ],
              ),
              SetupCard(
                children: [
                  _MenuRow(
                    icon: SettingSection.about.icon,
                    title: context.t.about_fotos,
                    onTap: () => openSection(SettingSection.about),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TitleRow extends StatelessWidget {
  const _TitleRow();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: Stack(
      alignment: Alignment.centerLeft,
      children: [
        IconButton(
          tooltip: context.t.close,
          onPressed: () => ContextHelper(context).pop(),
          icon: Icon(Icons.close, size: 20, color: context.colorScheme.onSurfaceVariant),
        ),
        const Align(
          child: Padding(padding: EdgeInsets.only(bottom: 4), child: ImmichTitleText(fontSize: 18)),
        ),
      ],
    ),
  );
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String title;

  /// How it stands, if there is something to say
  final String? state;
  final int badge;
  final VoidCallback onTap;

  const _MenuRow({required this.icon, required this.title, required this.onTap, this.state, this.badge = 0});

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon, color: context.primaryColor),
    title: Text(title, style: context.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500)),
    trailing: badge > 0
        ? Badge.count(count: badge)
        : (state == null
              ? null
              : Text(
                  state!,
                  style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceVariant),
                )),
    onTap: onTap,
  );
}

class _BackupRow extends ConsumerWidget {
  const _BackupRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(appConfigProvider.select((config) => config.backup));
    final isUploading = ref.watch(backupProvider.select((state) => state.uploadItems.isNotEmpty));
    final left = ref.watch(backupProvider.select((state) => state.remainderCount));
    final isPaused = config.pausedUntil?.isAfter(DateTime.now()) ?? false;
    return _MenuRow(
      icon: SettingSection.backup.icon,
      title: context.t.backup,
      state: switch (config.enabled) {
        false => context.t.disabled,
        true when isPaused => context.t.account_backup_paused,
        true when isUploading => context.t.account_backup_uploading,
        true when left > 0 => context.t.account_backup_left(count: left),
        true => context.t.account_up_to_date,
      },
      onTap: () => unawaited(context.pushRoute(const BackupRoute())),
    );
  }
}

class _SearchRow extends ConsumerWidget {
  const _SearchRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final looking = ref.watch(accountLookingProvider).valueOrNull;
    return _MenuRow(
      icon: SettingSection.people.icon,
      title: context.t.people_settings,
      state: looking == null
          ? null
          : !looking.isOn
          ? context.t.disabled
          : looking.done < looking.all
          ? context.t.account_looking(done: looking.done, all: looking.all)
          : context.t.account_up_to_date,
      onTap: () => unawaited(context.pushRoute(SettingsSubRoute(section: SettingSection.people))),
    );
  }
}

class _AssistantsRow extends ConsumerWidget {
  const _AssistantsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOn = ref.watch(agentsConnectedProvider).valueOrNull;
    return _MenuRow(
      icon: SettingSection.agents.icon,
      title: context.t.agents,
      state: switch (isOn) {
        null => null,
        true => context.t.enabled,
        false => context.t.disabled,
      },
      badge: ref.watch(waitingProposalsProvider),
      onTap: () => unawaited(context.pushRoute(SettingsSubRoute(section: SettingSection.agents))),
    );
  }
}

class _CloudRow extends ConsumerWidget {
  const _CloudRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(cloudAccountProvider);
    final needsSignIn = ref.watch(reconnectProvider);
    return _MenuRow(
      icon: Icons.cloud_outlined,
      title: context.t.cloud,
      state: switch (account) {
        _ when needsSignIn => context.t.cloud_sign_in_again,
        null => context.t.cloud_not_connected,
        _ => CloudProvider.drime.brand,
      },
      onTap: () => unawaited(context.pushRoute(const CloudRoute())),
    );
  }
}

/// Only there once a newer version is (never in a store build, where the store updates the app)
class _UpdateRow extends ConsumerWidget {
  const _UpdateRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdateProvider).valueOrNull;
    if (update == null) {
      return const SizedBox.shrink();
    }
    return ListTile(
      dense: true,
      leading: Icon(Icons.system_update_outlined, color: context.primaryColor),
      title: Text(context.t.about_open_update(version: update.version)),
      onTap: () => unawaited(launchUrl(update.page, mode: LaunchMode.externalApplication)),
    );
  }
}
