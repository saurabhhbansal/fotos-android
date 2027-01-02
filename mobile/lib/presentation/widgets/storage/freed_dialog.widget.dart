import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/utils/bytes_units.dart';

/// What became of the photos after they were to leave this phone
class FreedDialog extends StatelessWidget {
  final int deletedCount;
  final int keptCount;
  final int freedBytes;

  const FreedDialog({super.key, required this.deletedCount, required this.keptCount, required this.freedBytes});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: Icon(Icons.check_circle, color: context.colorScheme.primary, size: 48),
      title: Text(context.t.success),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.t.cleanup_deleted_assets(count: deletedCount),
            style: context.textTheme.labelLarge?.copyWith(fontSize: 16),
            textAlign: TextAlign.center,
          ),
          if (freedBytes > 0)
            Text(context.t.cleanup_freed(space: formatBytes(freedBytes)), textAlign: TextAlign.center),
          if (keptCount > 0) ...[
            const SizedBox(height: 16),
            Text(
              context.t.cleanup_kept_assets(count: keptCount),
              style: context.textTheme.labelLarge?.copyWith(fontSize: 16),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: 16),
          Text(
            context.t.cleanup_trash_hint,
            style: context.textTheme.labelLarge?.copyWith(fontSize: 16, color: context.primaryColor),
            textAlign: TextAlign.center,
          ),
        ],
      ),
      actions: [ElevatedButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.done))],
    );
  }
}
