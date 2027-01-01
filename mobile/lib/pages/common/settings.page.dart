import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart' hide Store;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/agents.provider.dart';
import 'package:immich_mobile/providers/test_version.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/settings/about_settings.dart';
import 'package:immich_mobile/widgets/settings/advanced_settings.dart';
import 'package:immich_mobile/widgets/settings/agent_settings.dart';
import 'package:immich_mobile/widgets/settings/asset_list_settings/asset_list_settings.dart';
import 'package:immich_mobile/widgets/settings/asset_viewer_settings/asset_viewer_settings.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/backup_settings.dart';
import 'package:immich_mobile/widgets/settings/beta_sync_settings/sync_status_and_actions.dart';
import 'package:immich_mobile/widgets/settings/free_up_space_settings.dart';
import 'package:immich_mobile/widgets/settings/notification_setting.dart';
import 'package:immich_mobile/widgets/settings/people_settings.dart';
import 'package:immich_mobile/widgets/settings/preference_settings/preference_setting.dart';
import 'package:immich_mobile/widgets/settings/restore_settings.dart';
import 'package:immich_ui/immich_ui.dart';

enum SettingSection {
  advanced(Icons.build_outlined),
  agents(Icons.auto_awesome_outlined),
  assetViewer(Icons.image_outlined),
  backup(Icons.cloud_upload_outlined),
  freeUpSpace(Icons.cleaning_services_outlined),
  notifications(Icons.notifications_none_rounded),
  people(Icons.people_outline_rounded),
  preferences(Icons.interests_outlined),
  restore(Icons.settings_backup_restore_rounded),
  timeline(Icons.auto_awesome_mosaic_outlined),
  beta(Icons.sync_outlined),
  about(Icons.info_outline);

  final IconData icon;

  String title(Translations t) => switch (this) {
    SettingSection.advanced => t.advanced,
    SettingSection.agents => t.agents,
    SettingSection.assetViewer => t.asset_viewer_settings_title,
    SettingSection.backup => t.backup,
    SettingSection.freeUpSpace => t.free_up_space,
    SettingSection.notifications => t.notifications,
    SettingSection.people => t.people_settings,
    SettingSection.preferences => t.preferences_settings_title,
    SettingSection.restore => t.restore_originals,
    SettingSection.timeline => t.asset_list_settings_title,
    SettingSection.beta => t.sync_status,
    SettingSection.about => t.about,
  };

  String subtitle(Translations t) => switch (this) {
    SettingSection.advanced => t.advanced_settings_tile_subtitle,
    SettingSection.agents => t.agents_subtitle,
    SettingSection.assetViewer => t.asset_viewer_settings_subtitle,
    SettingSection.backup => t.backup_settings_subtitle,
    SettingSection.freeUpSpace => t.free_up_space_settings_subtitle,
    SettingSection.notifications => t.setting_notifications_subtitle,
    SettingSection.people => t.people_settings_subtitle,
    SettingSection.preferences => t.preferences_settings_subtitle,
    SettingSection.restore => t.restore_originals_subtitle,
    SettingSection.timeline => t.asset_list_settings_subtitle,
    SettingSection.beta => t.sync_status_subtitle,
    SettingSection.about => t.about_subtitle,
  };

  Widget get widget => switch (this) {
    SettingSection.advanced => const AdvancedSettings(),
    SettingSection.agents => const AgentSettings(),
    SettingSection.assetViewer => const AssetViewerSettings(),
    SettingSection.backup => const BackupSettings(),
    SettingSection.freeUpSpace => const FreeUpSpaceSettings(),
    SettingSection.notifications => const NotificationSetting(),
    SettingSection.people => const PeopleSettings(),
    SettingSection.preferences => const PreferenceSetting(),
    SettingSection.restore => const RestoreSettings(),
    SettingSection.timeline => const AssetListSettings(),
    SettingSection.beta => const SyncStatusAndActions(),
    SettingSection.about => const AboutSettings(),
  };

  const SettingSection(this.icon);
}

/// The sync tools are only there in a version that is still being tried out.
List<SettingSection> _sections(WidgetRef ref) {
  final isTestVersion = ref.watch(isTestVersionProvider).valueOrNull ?? false;
  return [
    for (final section in SettingSection.values)
      if (section != SettingSection.beta || isTestVersion) section,
  ];
}

@RoutePage()
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(context.t.settings)),
      body: context.isMobile ? const _MobileLayout() : const _TabletLayout(),
    );
  }
}

class _MobileLayout extends ConsumerWidget {
  const _MobileLayout();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waiting = ref.watch(waitingProposalsProvider);
    final List<Widget> settings = _sections(ref)
        .expand(
          (setting) => setting == SettingSection.beta
              ? [
                  SettingsCard(
                    icon: Icons.sync_outlined,
                    title: context.t.sync_status,
                    subtitle: context.t.sync_status_subtitle,
                    onTap: () => context.pushRoute(const SyncStatusRoute()),
                  ),
                ]
              : [
                  SettingsCard(
                    title: setting.title(context.t),
                    subtitle: setting.subtitle(context.t),
                    icon: setting.icon,
                    badge: setting == SettingSection.agents ? waiting : 0,
                    onTap: () => context.pushRoute(SettingsSubRoute(section: setting)),
                  ),
                ],
        )
        .toList();
    return ListView(padding: const EdgeInsets.only(top: 10.0, bottom: 60), children: [...settings]);
  }
}

class _TabletLayout extends HookConsumerWidget {
  const _TabletLayout();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedSection = useState<SettingSection>(SettingSection.values.first);
    final waiting = ref.watch(waitingProposalsProvider);

    return Row(
      mainAxisAlignment: MainAxisAlignment.start,
      children: [
        Expanded(
          flex: 2,
          child: CustomScrollView(
            slivers: [
              ..._sections(ref).map(
                (s) => SliverToBoxAdapter(
                  child: ListTile(
                    title: Text(s.title(context.t)),
                    leading: Icon(s.icon),
                    trailing: s == SettingSection.agents && waiting > 0 ? Badge.count(count: waiting) : null,
                    selected: s.index == selectedSection.value.index,
                    selectedColor: context.primaryColor,
                    selectedTileColor: context.themeData.highlightColor,
                    onTap: () => selectedSection.value = s,
                  ),
                ),
              ),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(flex: 4, child: selectedSection.value.widget),
      ],
    );
  }
}

@RoutePage()
class SettingsSubPage extends StatelessWidget {
  const SettingsSubPage(this.section, {super.key});

  final SettingSection section;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(section.title(context.t))),
      body: section.widget,
    );
  }
}
