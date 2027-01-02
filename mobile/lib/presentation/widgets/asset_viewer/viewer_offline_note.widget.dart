import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/network.provider.dart';

/// Without a network, a photo that is not on the phone can only be shown small. Says so, so that nobody takes it for
/// damaged. (A video says by itself that it needs a connection.)
class ViewerOfflineNote extends ConsumerWidget {
  const ViewerOfflineNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAway = ref.watch(
      assetViewerProvider.select(
        (viewer) =>
            viewer.showingControls &&
            !viewer.showingDetails &&
            !viewer.isZoomed &&
            viewer.currentAsset?.isImage == true &&
            viewer.currentAsset?.hasLocal == false,
      ),
    );
    if (!isAway || ref.watch(isOfflineProvider).valueOrNull != true) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.bottomCenter,
      child: IgnorePointer(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, context.padding.bottom + 12),
          child: DecoratedBox(
            decoration: const BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.all(Radius.circular(20))),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.wifi_off_rounded, size: 16, color: Colors.white),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      context.t.offline_original_unavailable,
                      style: context.textTheme.labelMedium?.copyWith(color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
