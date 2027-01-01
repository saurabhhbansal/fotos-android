import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart' hide Store;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/common/settings.page.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/account.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/readonly_mode.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/locale_provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/providers/websocket.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/account_storage.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/app_bar_profile_info.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/app_bar_server_info.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/sign_out_dialog.dart';
import 'package:immich_mobile/widgets/common/immich_title_text.dart';
import 'package:immich_mobile/widgets/settings/about_settings.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class ImmichAppBarDialog extends HookConsumerWidget {
  const ImmichAppBarDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(localeProvider);
    final theme = context.themeData;
    final bool isHorizontal = !context.isMobile;
    final horizontalPadding = isHorizontal ? 100.0 : 20.0;
    final isLoggingOut = useState(false);
    final isReadonlyModeEnabled = ref.watch(readonlyModeProvider);

    useEffect(() {
      unawaited(ref.read(currentUserProvider.notifier).refresh());
      unawaited(ref.read(reconnectProvider.notifier).refresh());
      if (ref.read(currentUserProvider)?.id case final user?) {
        unawaited(ref.read(backupProvider.notifier).getBackupStatus(user));
      }
      return null;
    }, []);

    SizedBox buildTopRow() {
      return SizedBox(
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
              alignment: Alignment.center,
              child: Padding(padding: EdgeInsets.only(bottom: 4), child: ImmichTitleText(fontSize: 18)),
            ),
          ],
        ),
      );
    }

    ListTile buildActionButton(IconData icon, String text, Function() onTap, {Widget? trailing}) {
      return ListTile(
        dense: true,
        visualDensity: VisualDensity.standard,
        contentPadding: const EdgeInsets.only(left: 30, right: 30),
        minLeadingWidth: 40,
        leading: SizedBox(child: Icon(icon, color: theme.textTheme.labelLarge?.color?.withAlpha(250), size: 20)),
        title: Text(
          text,
          style: theme.textTheme.labelLarge?.copyWith(color: theme.textTheme.labelLarge?.color?.withAlpha(250)),
        ),
        onTap: onTap,
        trailing: trailing,
      );
    }

    ListTile buildSettingButton() {
      return buildActionButton(
        Icons.settings_outlined,
        context.t.settings,
        () => context.pushRoute(const SettingsRoute()),
      );
    }

    ListTile buildFreeUpSpaceButton() {
      return buildActionButton(
        Icons.cleaning_services_outlined,
        context.t.free_up_space,
        () => context.pushRoute(SettingsSubRoute(section: SettingSection.freeUpSpace)),
      );
    }

    ListTile buildAppLogButton() {
      return buildActionButton(
        Icons.assignment_outlined,
        context.t.profile_drawer_app_logs,
        () => context.pushRoute(const AppLogRoute()),
      );
    }

    Widget buildState(String? state) => Text(state ?? '', style: theme.textTheme.bodySmall);

    ListTile buildBackupButton() {
      final config = ref.watch(appConfigProvider.select((config) => config.backup));
      final isUploading = ref.watch(backupProvider.select((state) => state.uploadItems.isNotEmpty));
      final left = ref.watch(backupProvider.select((state) => state.remainderCount));
      final isPaused = config.pausedUntil?.isAfter(DateTime.now()) ?? false;
      return buildActionButton(
        Icons.backup_outlined,
        context.t.backup,
        () => context.pushRoute(const BackupRoute()),
        trailing: buildState(switch (config.enabled) {
          false => context.t.disabled,
          true when isPaused => context.t.account_backup_paused,
          true when isUploading => context.t.account_backup_uploading,
          true when left > 0 => context.t.account_backup_left(count: left),
          true => context.t.account_up_to_date,
        }),
      );
    }

    ListTile buildSearchButton() {
      final looking = ref.watch(accountLookingProvider).valueOrNull;
      return buildActionButton(
        Icons.people_outline_rounded,
        context.t.people_settings,
        () => context.pushRoute(SettingsSubRoute(section: SettingSection.people)),
        trailing: buildState(
          looking == null
              ? null
              : !looking.isOn
              ? context.t.disabled
              : looking.done < looking.all
              ? context.t.account_looking(done: looking.done, all: looking.all)
              : context.t.account_up_to_date,
        ),
      );
    }

    ListTile buildSignOutButton() {
      return buildActionButton(
        Icons.logout_rounded,
        context.t.sign_out,
        () async {
          if (isLoggingOut.value) {
            return;
          }

          // changes Drime doesn't have yet: one more try, then the person decides
          isLoggingOut.value = true;
          final hasUnsent = await DrimeService.instance
              .hasUnsent()
              .timeout(const Duration(seconds: 8))
              .catchError((_) => false);
          final away = await ref.read(driftProvider).freedAssetRepository.countAway();
          if (!context.mounted) {
            return;
          }
          isLoggingOut.value = false;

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
              isLoggingOut.value = true;
              await ref.read(authProvider.notifier).logout().whenComplete(() => isLoggingOut.value = false);
              if (!context.mounted) {
                return;
              }
              ref.read(websocketProvider.notifier).disconnect();
              if (!context.mounted) {
                return;
              }
              unawaited(context.replaceRoute(const LoginRoute()));
            case null:
          }
        },
        trailing: isLoggingOut.value
            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : null,
      );
    }

    Padding buildFooter() {
      return Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 20),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            InkWell(
              onTap: () {
                ContextHelper(context).pop();
                unawaited(
                  launchUrl(Uri.parse(isFromPlay ? fotosSupport : fotosWebsite), mode: LaunchMode.externalApplication),
                );
              },
              child: Text(
                isFromPlay ? context.t.about_support : context.t.about_website,
                style: context.textTheme.bodySmall,
              ),
            ),
            const SizedBox(width: 20, child: Text("•", textAlign: TextAlign.center)),
            InkWell(
              onTap: () {
                ContextHelper(context).pop();
                unawaited(launchUrl(Uri.parse(fotosSourcePage), mode: LaunchMode.externalApplication));
              },
              child: Text(context.t.profile_drawer_github, style: context.textTheme.bodySmall),
            ),
            const SizedBox(width: 20, child: Text("•", textAlign: TextAlign.center)),
            InkWell(
              onTap: () async {
                ContextHelper(context).pop();
                final packageInfo = await PackageInfo.fromPlatform();
                if (!context.mounted) {
                  return;
                }

                showFotosLicenses(context, packageInfo.version);
              },
              child: Text(context.t.licenses, style: context.textTheme.bodySmall),
            ),
          ],
        ),
      );
    }

    Padding buildReadonlyMessage() {
      return Padding(
        padding: const EdgeInsets.only(left: 10.0, right: 10.0),
        child: ListTile(
          dense: true,
          visualDensity: VisualDensity.standard,
          contentPadding: const EdgeInsets.only(left: 20, right: 20),
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(10))),
          minLeadingWidth: 20,
          tileColor: theme.primaryColor.withAlpha(80),
          title: Text(
            context.t.profile_drawer_readonly_mode,
            style: theme.textTheme.labelLarge?.copyWith(color: theme.textTheme.labelLarge?.color?.withAlpha(250)),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return Dismissible(
      behavior: HitTestBehavior.translucent,
      direction: DismissDirection.down,
      onDismissed: (_) => ContextHelper(context).pop(),
      key: const Key('app_bar_dialog'),
      child: Dialog(
        clipBehavior: Clip.hardEdge,
        alignment: Alignment.topCenter,
        insetPadding: EdgeInsets.only(
          top: isHorizontal ? 20 : 40,
          left: horizontalPadding,
          right: horizontalPadding,
          bottom: isHorizontal ? 20 : 100,
        ),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
        child: SizedBox(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(padding: const EdgeInsets.symmetric(horizontal: 8), child: buildTopRow()),
                Container(
                  decoration: BoxDecoration(
                    color: context.colorScheme.surface,
                    borderRadius: const BorderRadius.all(Radius.circular(10)),
                  ),
                  margin: const EdgeInsets.only(left: 12, right: 12, bottom: 8),
                  child: Column(
                    children: [
                      const AppBarProfileInfoBox(),
                      Divider(thickness: 4, color: context.colorScheme.surfaceContainer),
                      const AccountStorageSection(),
                      Divider(thickness: 4, color: context.colorScheme.surfaceContainer),
                      const AppBarServerInfo(),
                    ],
                  ),
                ),
                const ReconnectCard(),
                if (isReadonlyModeEnabled) buildReadonlyMessage(),
                buildBackupButton(),
                buildSearchButton(),
                buildFreeUpSpaceButton(),
                buildSettingButton(),
                buildAppLogButton(),
                buildSignOutButton(),
                buildFooter(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
