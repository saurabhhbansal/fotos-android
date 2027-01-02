import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/presentation/widgets/album/save_shared.dart';

/// A file that another app shows here goes into this phone's gallery, and is backed up like any other from there.
class SaveViewedAction extends AssetActionBuilder {
  const SaveViewedAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final file = ref.watch(assetsActionProvider(source)).whereType<ViewedFile>().singleOrNull;
    return file == null
        ? null
        : .new(
            icon: Icons.download,
            label: context.t.save_to_library,
            onAction: () => saveViewedFile(context, ref, file),
          );
  }
}
