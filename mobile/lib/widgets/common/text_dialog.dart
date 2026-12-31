import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';

/// Asks for a few words. Null when the person left without an answer; it is never empty.
Future<String?> askForText(BuildContext context, {required String title, String text = '', String? hint}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _TextDialog(title: title, text: text, hint: hint),
    );

class _TextDialog extends StatefulWidget {
  final String title;
  final String text;
  final String? hint;

  const _TextDialog({required this.title, required this.text, required this.hint});

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _text = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final text = _text.text.trim();
    if (text.isNotEmpty) {
      context.pop(text);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _text,
      autofocus: true,
      decoration: InputDecoration(hintText: widget.hint),
      onSubmitted: (_) => _done(),
    ),
    actions: [
      TextButton(onPressed: () => context.pop(), child: Text(context.t.cancel)),
      TextButton(onPressed: _done, child: Text(context.t.backup_controller_page_background_battery_info_ok)),
    ],
  );
}
