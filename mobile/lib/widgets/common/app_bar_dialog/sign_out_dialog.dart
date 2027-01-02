import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';

enum SignOutChoice { signOut, restore }

/// The question before signing out. It says what would be left behind: changes Drime doesn't have yet, and photos whose
/// original this app took off the phone. The latter can be restored first. Pops null to stay signed in.
class SignOutDialog extends StatelessWidget {
  final bool hasUnsent;
  final int originalsAway;

  const SignOutDialog({super.key, required this.hasUnsent, required this.originalsAway});

  @override
  Widget build(BuildContext context) {
    final isRisky = hasUnsent || originalsAway > 0;
    final content = [
      if (originalsAway > 0) context.t.app_bar_signout_originals_away(count: originalsAway),
      hasUnsent ? context.t.sign_out_unsent : context.t.app_bar_signout_dialog_content,
      context.t.sign_out_removes,
    ].join('\n\n');

    Widget button(String label, SignOutChoice? choice, {Color? color}) => TextButton(
      onPressed: () => Navigator.of(context).pop(choice),
      child: Text(
        label,
        style: TextStyle(color: color ?? context.primaryColor, fontWeight: FontWeight.bold),
      ),
    );

    return AlertDialog(
      title: Text(context.t.app_bar_signout_dialog_title),
      content: SingleChildScrollView(child: Text(content)),
      actions: [
        button(hasUnsent ? context.t.sign_out_wait : context.t.cancel, null),
        if (originalsAway > 0) button(context.t.restore_originals, .restore),
        button(
          isRisky ? context.t.sign_out_anyway : context.t.cloud_disconnect_confirm,
          .signOut,
          color: context.colorScheme.error,
        ),
      ],
    );
  }
}
