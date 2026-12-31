import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/domain/utils/text_links.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:url_launcher/url_launcher.dart';

/// Shows the whole address first. It is opened only when the person says so, since anybody can put one on a picture.
Future<void> showTextLink(BuildContext context, TextLink link) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => TextLinkSheet(link: link),
);

class TextLinkSheet extends StatelessWidget {
  final TextLink link;

  const TextLinkSheet({super.key, required this.link});

  @override
  Widget build(BuildContext context) {
    final address = link.address;
    final (icon, title, open) = switch (link.kind) {
      .web => (Icons.link, address!.host, context.t.photo_text_open),
      .mail => (Icons.mail_outline, context.t.photo_text_mail_title, context.t.photo_text_mail),
      .phone => (Icons.phone_outlined, context.t.photo_text_phone_title, context.t.photo_text_call),
      .message => (Icons.sms_outlined, context.t.photo_text_message_title, context.t.photo_text_message),
      .place => (Icons.place_outlined, context.t.photo_text_place_title, context.t.photo_text_map),
      .text => (Icons.notes, context.t.photo_text_code_title, ''),
    };
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon),
                const SizedBox(width: 12),
                Expanded(child: Text(title, style: context.textTheme.titleMedium)),
              ],
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: context.height * 0.4),
              child: SingleChildScrollView(child: SelectableText(link.shown)),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: () {
                    unawaited(Clipboard.setData(ClipboardData(text: link.shown)));
                    Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.copy),
                  label: Text(context.t.copy_to_clipboard),
                ),
                if (address != null) ...[
                  const SizedBox(width: 8),
                  FilledButton(onPressed: () => unawaited(_open(context, address)), child: Text(open)),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, Uri address) async {
    var isOpen = false;
    try {
      isOpen = await launchUrl(address, mode: LaunchMode.externalApplication);
    } on PlatformException {
      // no app for it
    }
    if (!context.mounted) {
      return;
    }
    if (isOpen) {
      Navigator.of(context).pop();
    } else {
      ImmichToast.show(context: context, msg: context.t.photo_text_no_app, toastType: ToastType.error);
    }
  }
}
