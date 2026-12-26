import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart' hide Store;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/widgets/common/immich_logo.dart';
import 'package:immich_mobile/widgets/common/immich_title_text.dart';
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
        SettingListTile(
          leading: const Icon(Icons.public),
          title: context.t.about_website,
          subtitle: Uri.parse(fotosWebsite).host,
          onTap: () => open(fotosWebsite),
        ),
        SettingListTile(
          leading: const Icon(Icons.bug_report_outlined),
          title: context.t.about_report,
          subtitle: context.t.about_report_description,
          onTap: () => open('$fotosSource/issues'),
        ),
        SettingListTile(
          leading: const Icon(Icons.code),
          title: context.t.about_source,
          subtitle: context.t.about_source_description,
          onTap: () => open(fotosSource),
        ),
        SettingListTile(
          leading: const Icon(Icons.description_outlined),
          title: context.t.licenses,
          subtitle: context.t.about_licenses_description,
          onTap: () => showFotosLicenses(context, info?.version),
        ),
      ],
    );
  }
}
