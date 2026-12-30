import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:immich_ui/immich_ui.dart';

/// Removes phone copies whose photo stays in Drime, after Drime confirmed each one (see [CleanupService]). Comparing many
/// photos, or a long video, takes a while: then a dialog shows how far it is and can stop it, and nothing is removed.
Future<({int deleted, int kept})> removeFromPhone(
  BuildContext context,
  WidgetRef ref,
  List<String> localIds, {
  Map<String, String> uploaded = const {},
  bool trash = true,
  bool smallCopies = false,
}) async {
  final service = ref.read(cleanupServiceProvider);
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
        builder: (_) => _ComparingDialog(done: done, total: localIds.length, onCancel: () => isCancelled = true),
      ).whenComplete(() => isOpen = false),
    );
  });

  try {
    return await service.removeStoredInDrime(
      localIds,
      uploaded: uploaded,
      trash: trash,
      smallCopies: smallCopies,
      progress: (count, _) => done.value = count,
      isCancelled: () => isCancelled,
    );
  } finally {
    opening.cancel();
    if (isOpen && navigator.mounted) {
      navigator.pop();
    }
  }
}

/// What to tell when a small copy of these photos is still on the phone; null when there is none
String? smallCopiesStay(BuildContext context, Set<String> remoteIds) =>
    remoteIds.isEmpty ? null : context.t.small_copies_stay(count: remoteIds.length);

class _ComparingDialog extends StatelessWidget {
  final ValueNotifier<int> done;
  final int total;
  final VoidCallback onCancel;

  const _ComparingDialog({required this.done, required this.total, required this.onCancel});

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
              Text(
                context.t.cleanup_comparing(count: count, total: total),
                textAlign: .center,
              ),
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
