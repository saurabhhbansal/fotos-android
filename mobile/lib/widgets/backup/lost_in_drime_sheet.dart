import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';

/// Which photos are neither on this phone nor in Drime any more. The small copy of one is never removed because of that.
class LostInDrimeSheet extends ConsumerWidget {
  final List<FreedAsset> lost;

  const LostInDrimeSheet({super.key, required this.lost});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    mainAxisSize: .min,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Text(context.t.lost_in_drime, style: context.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(context.t.lost_in_drime_description),
          ],
        ),
      ),
      Flexible(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: lost.length,
          itemBuilder: (context, index) {
            final photo = lost[index];
            final date = MaterialLocalizations.of(context).formatMediumDate(photo.takenAt.toLocal());
            return ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(photo.name),
              subtitle: Text(photo.copyId == null ? date : '$date • ${context.t.lost_in_drime_copy}'),
            );
          },
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: TextButton(
          onPressed: () async {
            // (the sheet is gone by the time the answer is there)
            final container = ProviderScope.containerOf(context);
            Navigator.of(context).pop();
            await DrimeService.instance.freed(null, isSeen: true);
            container.invalidate(lostInDrimeProvider);
          },
          child: Text(context.t.lost_in_drime_seen),
        ),
      ),
    ],
  );
}
