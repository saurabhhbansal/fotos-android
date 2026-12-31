import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/share.action.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_title.widget.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/common/text_dialog.dart';

enum _Choice { favorite, share, rename, cover, remove, lessDays, lessPlace, lessPerson, delete }

/// What can be changed about a memory. The photos themselves always stay in the library.
class MemoryMenu extends ConsumerWidget {
  final Memory memory;

  /// The one in front
  final BaseAsset asset;

  /// Shows the memory as it is now; null: it is gone.
  final void Function(Memory? memory) onChanged;

  const MemoryMenu({super.key, required this.memory, required this.asset, required this.onChanged});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    PopupMenuItem<_Choice> item(_Choice choice, IconData icon, String text) => PopupMenuItem(
      value: choice,
      child: ListTile(leading: Icon(icon), title: Text(text), contentPadding: EdgeInsets.zero),
    );
    return PopupMenuButton<_Choice>(
      tooltip: t.more,
      icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
      onSelected: (choice) => unawaited(_do(context, ref, choice)),
      itemBuilder: (_) => [
        item(
          .favorite,
          memory.isFavorite ? Icons.favorite : Icons.favorite_outline,
          memory.isFavorite ? t.unfavorite : t.favorite,
        ),
        item(.share, Icons.share_rounded, t.share),
        item(.rename, Icons.edit_outlined, t.rename),
        item(.cover, Icons.image_outlined, t.memory_make_cover),
        item(.remove, Icons.remove_circle_outline, t.remove_photo_from_memory),
        const PopupMenuDivider(),
        if (memory.kind != MemoryKind.custom) item(.lessDays, Icons.event_busy_outlined, t.memory_less_day),
        if (memory.name != null && (memory.kind == MemoryKind.trip || memory.kind == MemoryKind.town))
          item(.lessPlace, Icons.wrong_location_outlined, t.memory_less_place(place: memory.name!)),
        if (memory.personId != null)
          item(.lessPerson, Icons.person_off_outlined, t.memory_less_person(name: memory.name ?? '')),
        item(.delete, Icons.delete_outline, t.memory_delete),
      ],
    );
  }

  Future<void> _do(BuildContext context, WidgetRef ref, _Choice choice) async {
    final t = context.t;
    final toast = ref.read(toastServiceProvider);
    // (the page may be closed by then)
    final container = ProviderScope.containerOf(context, listen: false);
    Future<bool> change(String action, [Map<String, Object?> how = const {}]) async {
      try {
        await DrimeService.instance.changeMemory(action, id: memory.id, how: how);
        container.invalidate(memoriesProvider);
        return true;
      } catch (error, stack) {
        handleError(error, stack: stack, description: 'Failed to change a memory');
        return false;
      }
    }

    switch (choice) {
      case .favorite:
        if (await change('favorite', {'on': !memory.isFavorite})) {
          onChanged(memory.copyWith(isFavorite: !memory.isFavorite));
        }
      case .share:
        await shareAssets(context, ref, memory.assets);
      case .rename:
        final title = await askForText(context, title: t.rename, text: getMemoryTitle(t, memory));
        if (title != null && await change('rename', {'title': title})) {
          onChanged(memory.copyWith(title: title));
        }
      case .cover:
        if (await change('cover', {
          'ids': [photoName(asset)],
        })) {
          onChanged(memory.copyWith(cover: asset));
          toast.success(t.memory_cover_changed);
        }
      case .remove:
        if (await change('remove', {
          'ids': [photoName(asset)],
        })) {
          final left = memory.assets.where((photo) => photo.id != asset.id).toList();
          onChanged(left.length < MemoryRules.least ? null : memory.copyWith(assets: left));
          toast.success(t.memory_photo_removed);
        }
      case .lessDays:
        final date = asset.createdAt.toLocal();
        if (await change('less', {
          'days': [MemoryRules.day(date)],
        })) {
          final left = memory.assets
              .where((photo) => MemoryRules.day(photo.createdAt.toLocal()) != MemoryRules.day(date))
              .toList();
          onChanged(left.length < MemoryRules.least ? null : memory.copyWith(assets: left));
          toast.success(t.memory_less_done);
        }
      case .lessPlace:
        if (await change('less', {'place': memory.name})) {
          onChanged(null);
          toast.success(t.memory_less_done);
        }
      case .lessPerson:
        if (await change('less', {'person': memory.personId})) {
          onChanged(null);
          toast.success(t.memory_less_done);
        }
      case .delete:
        final isSure = await showDialog<bool>(
          context: context,
          builder: (_) => ConfirmDialog(title: t.memory_delete, content: t.memory_delete_hint, ok: t.delete),
        );
        if (isSure == true && await change('delete')) {
          onChanged(null);
        }
    }
  }
}
