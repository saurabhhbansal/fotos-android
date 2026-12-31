import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/common/settings.page.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:url_launcher/url_launcher.dart';

/// The account belongs to Drime, and so does deleting it. What that takes along is said here, then Drime's own page for it
/// opens (`DeleteAccountPage` of the iPhone app).
class DeleteAccountPage extends StatelessWidget {
  /// Leads straight to "Delete account" in Drime's settings (looked up in Drime's web app, 31 Dec 2026)
  static const page = 'https://app.drime.cloud/account-settings#delete-account';

  const DeleteAccountPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Scaffold(
      appBar: AppBar(title: Text(t.account_delete_title)),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (final (icon, text) in [
            (Icons.warning_amber_rounded, t.account_delete_what),
            (Icons.people_outline_rounded, t.account_delete_shared),
            (Icons.credit_card_rounded, t.account_delete_plan),
            (Icons.photo_library_outlined, t.account_delete_phone),
          ])
            ListTile(leading: Icon(icon), title: Text(text)),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.settings_backup_restore_rounded),
            title: Text(t.restore_originals),
            subtitle: Text(t.account_delete_first),
            onTap: () => unawaited(context.pushRoute(SettingsSubRoute(section: SettingSection.restore))),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
            child: FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                backgroundColor: context.colorScheme.error,
                foregroundColor: context.colorScheme.onError,
              ),
              onPressed: () => unawaited(launchUrl(Uri.parse(page), mode: LaunchMode.externalApplication)),
              child: Text(t.account_delete_continue),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              t.account_delete_how,
              style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
