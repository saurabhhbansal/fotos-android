import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

final _stateProvider = Provider.family.autoDispose<List<String>?, ActionSource>((ref, source) {
  final stackIds = ref.watch(ownedAssetsActionProvider(source)).map((asset) => asset.stackId).nonNulls.toSet();
  return stackIds.isEmpty ? null : stackIds.toList(growable: false);
}, dependencies: [ownedAssetsActionProvider]);

/// Takes a stack apart again. Nobody puts photos into one by hand (the iPhone app has no stacks of that kind): the app
/// makes one for a photo and its edited version.
class UnstackAction extends AssetActionBuilder {
  const UnstackAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    if (ref.watch(_stateProvider(source).select((stackIds) => stackIds == null))) {
      return null;
    }

    return .new(
      icon: Icons.layers_clear_outlined,
      label: context.t.unstack,
      onAction: () => _unstack(context, ref),
    );
  }

  Future<void> _unstack(BuildContext context, WidgetRef ref) async {
    final stackIds = ref.read(_stateProvider(source));
    if (stackIds == null) {
      return;
    }

    final message = context.t.unstacked_assets_count(count: ref.read(ownedAssetsActionProvider(source)).length);
    final assetService = ref.read(assetServiceProvider);
    final toastService = ref.read(toastServiceProvider);
    final clearSelection = ref.read(clearSelectionProvider(source));

    try {
      await assetService.unstack(stackIds);
      toastService.success(message);
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to take the stack apart");
    }
  }
}
