import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/timeline/multiselect.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/utils/asset_filter.dart';

class ActionItem {
  final IconData icon;
  final String label;
  final FutureOr<void> Function() onAction;
  final FutureOr<void> Function()? onSecondaryAction;

  const ActionItem({required this.icon, required this.label, required this.onAction, this.onSecondaryAction});
}

abstract class ActionBuilder {
  const ActionBuilder();

  // null when the action is not applicable for the current context
  ActionItem? create(BuildContext context, WidgetRef ref);
}

final assetsActionProvider = Provider.family.autoDispose<AssetFilter<BaseAsset>, ActionSource>(
  (ref, source) => AssetFilter(switch (source) {
    .timeline => ref.watch(multiSelectProvider.select((s) => s.selectedAssets)),
    .viewer => switch (ref.watch(assetViewerProvider.select((s) => s.currentAsset))) {
      final BaseAsset asset => {asset},
      null => const <BaseAsset>{},
    },
  }),
  dependencies: [multiSelectProvider],
);

final clearSelectionProvider = Provider.family.autoDispose<VoidCallback, ActionSource>((ref, source) {
  if (source == .timeline) {
    return ref.read(multiSelectProvider.notifier).reset;
  }

  return () {};
}, dependencies: [multiSelectProvider]);

final ownedAssetsActionProvider = Provider.family.autoDispose<AssetFilter<RemoteAsset>, ActionSource>(
  (ref, source) => ref.watch(assetsActionProvider(source)).owned(ref.watch(authUserProvider).id),
  dependencies: [assetsActionProvider],
);

/// Photos whose favorite, date and place can be changed: those in Drime, and those that are only on this phone. The rest
/// belongs to somebody else.
typedef ChangeableAssets = ({List<BaseAsset> inDrime, List<LocalAsset> here, List<BaseAsset> others});

final changeableAssetsActionProvider = Provider.family.autoDispose<ChangeableAssets, ActionSource>((ref, source) {
  final user = ref.watch(authUserProvider).id;
  final (inDrime, here, others) = (<BaseAsset>[], <LocalAsset>[], <BaseAsset>[]);
  for (final asset in ref.watch(assetsActionProvider(source))) {
    switch (asset) {
      case ViewedFile():
        others.add(asset);
      case RemoteAsset(:final ownerId):
        (ownerId == user ? inDrime : others).add(asset);
      case LocalAsset(remoteAssetId: null):
        here.add(asset);
      case LocalAsset():
        inDrime.add(asset);
    }
  }
  return (inDrime: inDrime, here: here, others: others);
}, dependencies: [assetsActionProvider]);

/// Those that could not be changed stay selected; without any the selection ends.
final keepSelectedProvider = Provider.family.autoDispose<void Function(Iterable<BaseAsset>), ActionSource>((
  ref,
  source,
) {
  if (source == .timeline) {
    final selection = ref.read(multiSelectProvider.notifier);
    return (assets) => assets.isEmpty ? selection.reset() : selection.keep(assets);
  }

  return (_) {};
}, dependencies: [multiSelectProvider]);

/// What was changed, and how many of the selected photos were not
String changedMessage(BuildContext context, String message, int leftOut) =>
    leftOut == 0 ? message : '$message\n${context.t.changed_left_out(count: leftOut)}';

abstract class AssetActionBuilder extends ActionBuilder {
  final ActionSource source;

  const AssetActionBuilder({required this.source});
}
