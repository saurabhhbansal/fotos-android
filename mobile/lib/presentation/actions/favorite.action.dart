import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/phone_hearts.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';

typedef _State = ({bool shouldFavorite, List<String> assetIds, List<LocalAsset> here, List<BaseAsset> others});

final _stateProvider = Provider.family.autoDispose<_State?, ActionSource>((ref, source) {
  final (:inDrime, :here, :others) = ref.watch(changeableAssetsActionProvider(source));
  if (inDrime.isEmpty && here.isEmpty) {
    return null;
  }

  final shouldFavorite = [...inDrime, ...here].any((asset) => !asset.isFavorite);
  return (
    shouldFavorite: shouldFavorite,
    assetIds: [
      for (final asset in inDrime)
        if (asset.isFavorite != shouldFavorite) asset.remoteId!,
    ],
    here: [
      for (final asset in here)
        if (asset.isFavorite != shouldFavorite) asset,
    ],
    others: others,
  );
}, dependencies: [changeableAssetsActionProvider]);

class FavoriteAction extends AssetActionBuilder {
  const FavoriteAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final shouldFavorite = ref.watch(_stateProvider(source).select((state) => state?.shouldFavorite));
    if (shouldFavorite == null) {
      return null;
    }

    return .new(
      icon: shouldFavorite ? Icons.favorite_border_rounded : Icons.favorite_rounded,
      label: shouldFavorite ? context.t.favorite : context.t.unfavorite,
      onAction: () => _favorite(context, ref),
    );
  }

  Future<void> _favorite(BuildContext context, WidgetRef ref) async {
    final state = ref.read(_stateProvider(source));
    if (state == null) {
      return;
    }

    final (:shouldFavorite, :assetIds, :here, :others) = state;
    final t = context.t;
    final assetService = ref.read(assetServiceProvider);
    final hearts = ref.read(phoneHeartsProvider);
    final toastService = ref.read(toastServiceProvider);
    final keepSelected = ref.read(keepSelectedProvider(source));

    try {
      if (assetIds.isNotEmpty) {
        await assetService.update(assetIds, isFavorite: .some(shouldFavorite));
        // into the phone's gallery too
        unawaited(hearts.look());
      }
      final done = here.isEmpty ? here : await hearts.set(here, isFavorite: shouldFavorite);
      final left = [...others, ...here.where((asset) => !done.contains(asset))];
      final count = assetIds.length + done.length;
      final message = shouldFavorite
          ? t.favorite_action_prompt(count: count)
          : t.unfavorite_action_prompt(count: count);
      if (count == 0) {
        toastService.error(t.changed_left_out(count: left.length));
      } else {
        toastService.success(left.isEmpty ? message : '$message\n${t.changed_left_out(count: left.length)}');
      }
      keepSelected(left);
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to update favorite status for assets");
    }
  }
}
