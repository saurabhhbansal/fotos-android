import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart' hide Store;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/drime/tips.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/common/report_problem.page.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/immich_logo.dart';
import 'package:immich_mobile/widgets/common/immich_title_text.dart';
import 'package:immich_mobile/widgets/settings/delete_account_page.dart';
import 'package:immich_mobile/widgets/settings/tips_page.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

void showFotosLicenses(BuildContext context, String? version) => showLicensePage(
  context: context,
  applicationIcon: const Padding(padding: EdgeInsetsGeometry.symmetric(vertical: 10), child: ImmichLogo(size: 40)),
  applicationName: 'Fotos',
  applicationVersion: version,
  applicationLegalese:
      'Made from Immich’s app (© Immich contributors), changed for Drime. '
      'Free software under the GNU Affero General Public License 3.0, without any warranty.',
);

class AboutSettings extends HookConsumerWidget {
  const AboutSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = useFuture(useMemoized(PackageInfo.fromPlatform)).data;
    final update = ref.watch(appUpdateProvider);

    void open(String url) => unawaited(launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication));

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 24),
      children: [
        const Center(child: ImmichLogo(size: 88)),
        const SizedBox(height: 8),
        const Center(child: ImmichTitleText()),
        Center(
          child: Text(
            info == null ? '' : '${context.t.version} ${info.version} (${info.buildNumber})',
            style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 24),
        if (!isFromPlay)
          SettingListTile(
            leading: const Icon(Icons.system_update_outlined),
            title: context.t.about_updates,
            subtitle: update.when(
              skipLoadingOnRefresh: false,
              data: (update) =>
                  update == null ? context.t.about_no_update : context.t.about_open_update(version: update.version),
              error: (_, _) => context.t.about_check_failed,
              loading: () => context.t.about_checking,
            ),
            onTap: () => switch (update.valueOrNull) {
              final available? => open('${available.page}'),
              null => ref.invalidate(appUpdateProvider),
            },
          ),
        if (!isFromPlay)
          SettingListTile(
            leading: const Icon(Icons.public),
            title: context.t.about_website,
            subtitle: Uri.parse(fotosWebsite).host,
            onTap: () => open(fotosWebsite),
          ),
        SettingListTile(
          leading: const Icon(Icons.auto_awesome_outlined),
          title: context.t.whats_new,
          onTap: () => context.pushRoute(const WhatsNewRoute()),
        ),
        SettingListTile(
          leading: const Icon(Icons.bug_report_outlined),
          title: context.t.about_report,
          subtitle: context.t.about_report_description,
          onTap: () => unawaited(showReportPage(context)),
        ),
        // (none when Google Play has nothing to sell to this person)
        if (isFromPlay && ref.watch(tipsProvider.select((tips) => tips.products.isNotEmpty)))
          SettingListTile(
            leading: const Icon(Icons.favorite_border_rounded),
            title: context.t.tips,
            subtitle: context.t.tips_description,
            onTap: () =>
                unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TipsPage()))),
          ),
        SettingListTile(
          leading: const Icon(Icons.privacy_tip_outlined),
          title: context.t.about_privacy,
          subtitle: context.t.about_privacy_description,
          onTap: () => open(fotosPrivacy),
        ),
        SettingListTile(
          leading: const Icon(Icons.gavel_outlined),
          title: context.t.about_terms,
          onTap: () => open(fotosTerms),
        ),
        SettingListTile(
          leading: const Icon(Icons.code),
          title: context.t.about_source,
          subtitle: context.t.about_source_description,
          onTap: () => open(fotosSourcePage),
        ),
        SettingListTile(
          leading: const Icon(Icons.description_outlined),
          title: context.t.licenses,
          subtitle: context.t.about_licenses_description,
          onTap: () => showFotosLicenses(context, info?.version),
        ),
        SettingListTile(
          leading: Icon(Icons.person_remove_outlined, color: context.colorScheme.error),
          title: context.t.account_delete,
          onTap: () =>
              unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DeleteAccountPage()))),
        ),
      ],
    );
  }
}
