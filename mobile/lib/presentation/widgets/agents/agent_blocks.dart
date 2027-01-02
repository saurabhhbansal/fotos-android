import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/services/secret_clipboard.dart';

/// The pieces the page "AI assistants" is made of

class AgentTitle extends StatelessWidget {
  final String text;

  const AgentTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: Text(text, style: context.textTheme.titleMedium?.copyWith(color: context.primaryColor)),
  );
}

class AgentAbout extends StatelessWidget {
  final String text;

  const AgentAbout(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
    child: Text(text, style: context.textTheme.bodyMedium),
  );
}

class AgentButton extends StatelessWidget {
  final String text;
  final VoidCallback? onPressed;

  const AgentButton(this.text, this.onPressed, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
    child: FilledButton(onPressed: onPressed, child: Text(text)),
  );
}

/// Text to copy. A key is shown only in part.
class AgentCopyTile extends StatelessWidget {
  static const _shown = 12;

  final String title;
  final String value;
  final bool isSecret;

  const AgentCopyTile({required this.title, required this.value, this.isSecret = false, super.key});

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(title),
    subtitle: Text(
      isSecret ? '${value.substring(0, value.length < _shown ? value.length : _shown)}••••••••' : value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: const Icon(Icons.copy_rounded),
    onTap: () async {
      await (isSecret ? SecretClipboard.instance.copy(value) : Clipboard.setData(ClipboardData(text: value)));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.t.copied_to_clipboard)));
      }
    },
  );
}
