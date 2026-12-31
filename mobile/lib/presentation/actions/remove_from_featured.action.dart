import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/featured.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

final _stateProvider = Provider.family.autoDispose<List<String>?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source));
  final assetIds = assets.assets.map(photoName).toList(growable: false);
  return assetIds.isEmpty ? null : assetIds;
}, dependencies: [assetsActionProvider]);

class RemoveFromFeaturedAction extends AssetActionBuilder {
  const RemoveFromFeaturedAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final assetIds = ref.watch(_stateProvider(source));
    if (assetIds == null) {
      return null;
    }

    return .new(
      icon: Icons.star_outline,
      label: context.t.remove_from_featured,
      onAction: () => _remove(context, ref, assetIds),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, List<String> assetIds) async {
    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));

    try {
      await DrimeService.instance.removeFromFeatured(assetIds);
      ref.invalidate(featuredProvider);
      if (!context.mounted) {
        return;
      }

      toastService.success(context.t.removed_from_featured);
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to take the photos out of Featured Photos");
    }
  }
}
