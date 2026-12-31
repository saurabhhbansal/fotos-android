import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/utils/error_handler.dart';

final _stateProvider = Provider.family.autoDispose<List<String>?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source));
  final assetIds = [
    for (final asset in assets.assets)
      if (asset is RemoteAsset) asset.id else if (asset.checksum case final checksum?) SmartIndex.phoneId(checksum),
  ];
  return assetIds.isEmpty ? null : assetIds;
}, dependencies: [assetsActionProvider]);

/// Takes photos out of the ones of a person. The app does not put them back there.
class NotThisPersonAction extends AssetActionBuilder {
  final String personId;

  const NotThisPersonAction({required super.source, required this.personId});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final assetIds = ref.watch(_stateProvider(source));
    if (assetIds == null) {
      return null;
    }

    return .new(
      icon: Icons.person_remove_outlined,
      label: context.t.not_this_person,
      onAction: () => _remove(ref, assetIds),
    );
  }

  Future<void> _remove(WidgetRef ref, List<String> assetIds) async {
    final clearSelection = ref.read(clearSelectionProvider(source));
    try {
      await ref.read(Store.people).removeFrom(personId, assetIds);
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to take photos from a person');
    }
  }
}
