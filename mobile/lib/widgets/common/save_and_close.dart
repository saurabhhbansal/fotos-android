import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/utils/close_route.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';

/// "Cancel" and "Save" of a dialog that closes once something is saved. It saves one time, however often it is tapped.
class SaveAndCloseButtons<T extends Object> extends StatefulWidget {
  /// Returns what the dialog closes with. null: it stays open, as when something is missing
  final Future<T?> Function() onSave;

  /// What to say about an error, if more can be said than that there was one
  final String? Function(BuildContext context, Object error)? describe;

  const SaveAndCloseButtons({super.key, required this.onSave, this.describe});

  @override
  State<SaveAndCloseButtons<T>> createState() => _SaveAndCloseButtonsState<T>();
}

class _SaveAndCloseButtonsState<T extends Object> extends State<SaveAndCloseButtons<T>> {
  bool _isSaving = false;

  Future<void> _save() async {
    if (_isSaving) {
      return;
    }
    final dialog = ModalRoute.of(context);
    setState(() => _isSaving = true);
    try {
      final saved = await widget.onSave();
      if (saved != null && mounted) {
        dialog?.close(saved);
      }
    } catch (error) {
      dPrint(() => 'Not saved: $error');
      if (mounted) {
        ImmichToast.show(
          context: context,
          msg: widget.describe?.call(context, error) ?? context.t.scaffold_body_error_occurred,
          gravity: ToastGravity.BOTTOM,
          toastType: ToastType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => OverflowBar(
    alignment: MainAxisAlignment.end,
    spacing: 8,
    children: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.cancel)),
      TextButton(
        onPressed: _isSaving ? null : _save,
        child: _isSaving
            ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : Text(context.t.save, style: const TextStyle(fontWeight: FontWeight.bold)),
      ),
    ],
  );
}
