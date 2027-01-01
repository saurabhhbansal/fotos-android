import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_ui/immich_ui.dart';

/// Runs [work], and once that takes a while shows how far it is of [total], as [label] puts it. The dialog can ask the
/// work to stop.
Future<T> runWithProgress<T>(
  BuildContext context, {
  required int total,
  required String Function(BuildContext context, int done) label,
  required Future<T> Function(void Function(int done) progress, bool Function() isCancelled) work,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final done = ValueNotifier(0);
  var isCancelled = false;
  var isOpen = false;

  final opening = Timer(const Duration(milliseconds: 600), () {
    if (!navigator.mounted) {
      return;
    }
    isOpen = true;
    unawaited(
      showDialog<void>(
        context: navigator.context,
        barrierDismissible: false,
        builder: (_) => _ProgressDialog(done: done, total: total, label: label, onCancel: () => isCancelled = true),
      ).whenComplete(() => isOpen = false),
    );
  });

  try {
    return await work((count) => done.value = count, () => isCancelled);
  } finally {
    opening.cancel();
    if (isOpen && navigator.mounted) {
      navigator.pop();
    }
  }
}

class _ProgressDialog extends StatelessWidget {
  final ValueNotifier<int> done;
  final int total;
  final String Function(BuildContext context, int done) label;
  final VoidCallback onCancel;

  const _ProgressDialog({required this.done, required this.total, required this.label, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        content: ValueListenableBuilder(
          valueListenable: done,
          builder: (context, count, _) => Column(
            mainAxisSize: .min,
            children: [
              CircularProgressIndicator(value: count > 0 && total > 0 ? count / total : null),
              const SizedBox(height: 16),
              Text(label(context, count), textAlign: .center),
            ],
          ),
        ),
        actions: [
          ImmichTextButton(
            onPressed: () {
              onCancel();
              Navigator.of(context).pop();
            },
            labelText: context.t.cancel,
          ),
        ],
      ),
    );
  }
}
