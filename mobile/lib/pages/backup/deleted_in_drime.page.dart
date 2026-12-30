import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/upload.action.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

/// Photos of this phone that were in Drime and were deleted there. The backup leaves them alone; here they are sent again.
@RoutePage()
class DeletedInDrimePage extends ConsumerWidget {
  const DeletedInDrimePage({super.key});

  Future<void> _backUp(BuildContext context, WidgetRef ref, List<LocalAsset> assets) async {
    final sync = ref.read(backgroundSyncProvider);
    try {
      await uploadAssets(context, ref, assets, showProgress: true);
      // (the list follows from what Drime has now)
      await sync.syncRemote();
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to back up what was deleted in Drime');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assets = ref.watch(deletedInDrimeProvider).value ?? const <LocalAsset>[];
    return Scaffold(
      appBar: AppBar(title: Text(context.t.deleted_in_drime)),
      body: ListView.builder(
        padding: const EdgeInsets.only(bottom: 32),
        itemCount: assets.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: .start,
                children: [
                  Text(context.t.deleted_in_drime_description, style: context.textTheme.bodyMedium),
                  if (assets.length > 1) ...[
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: () => unawaited(_backUp(context, ref, assets)),
                      child: Text(context.t.deleted_in_drime_again),
                    ),
                  ],
                ],
              ),
            );
          }
          final asset = assets[index - 1];
          return ListTile(
            title: Text(asset.name, style: context.textTheme.labelLarge),
            subtitle: Text(MaterialLocalizations.of(context).formatMediumDate(asset.createdAt.toLocal())),
            leading: ClipRRect(
              borderRadius: const BorderRadius.all(Radius.circular(12)),
              child: SizedBox(
                width: 64,
                height: 64,
                child: Thumbnail.fromAsset(asset: asset, size: const Size(64, 64), fit: BoxFit.cover),
              ),
            ),
            trailing: TextButton(
              onPressed: () => unawaited(_backUp(context, ref, [asset])),
              child: Text(context.t.deleted_in_drime_one),
            ),
          );
        },
      ),
    );
  }
}
