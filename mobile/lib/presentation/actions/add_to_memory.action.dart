import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_title.widget.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/text_dialog.dart';

final _stateProvider = Provider.family.autoDispose<List<String>, ActionSource>(
  (ref, source) => [for (final photo in ref.watch(assetsActionProvider(source)).assets) photoName(photo)],
  dependencies: [assetsActionProvider],
);

/// Makes a memory of the chosen photos, or adds them to one
class AddToMemoryAction extends AssetActionBuilder {
  const AddToMemoryAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final photos = ref.watch(_stateProvider(source));
    if (photos.isEmpty) {
      return null;
    }
    return .new(
      icon: Icons.auto_awesome_motion_outlined,
      label: context.t.memory_add_to,
      onAction: () => _add(context, ref, photos),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref, List<String> photos) async {
    final t = context.t;
    final container = ProviderScope.containerOf(context, listen: false);
    final clearSelection = ref.read(clearSelectionProvider(source));
    final List<Memory> memories;
    try {
      memories = await container.read(memoriesProvider.future);
    } catch (error, stack) {
      return handleError(error, stack: stack, description: 'Failed to read the memories');
    }
    if (!context.mounted) {
      return;
    }
    final isEnough = photos.length >= MemoryRules.least;
    if (memories.isEmpty && !isEnough) {
      return container.read(toastServiceProvider).error(t.memory_needs_three);
    }
    final chosen = await showModalBottomSheet<(Memory?,)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.add),
                title: Text(t.memory_new),
                subtitle: isEnough ? null : Text(t.memory_needs_three),
                enabled: isEnough,
                onTap: () => Navigator.of(sheet).pop((null,)),
              ),
              for (final memory in memories)
                ListTile(
                  leading: const Icon(Icons.auto_awesome_motion_outlined),
                  title: Text(getMemoryTitle(t, memory)),
                  onTap: () => Navigator.of(sheet).pop((memory,)),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !context.mounted) {
      return;
    }
    final (memory,) = chosen;
    final title = memory == null ? await askForText(context, title: t.memory_new) : null;
    if (memory == null && title == null) {
      return;
    }
    try {
      await DrimeService.instance.changeMemory(
        memory == null ? 'make' : 'add',
        id: memory?.id,
        how: {'title': ?title, 'ids': photos},
      );
      container
        ..invalidate(memoriesProvider)
        ..read(toastServiceProvider).success(memory == null ? t.memory_made : t.memory_added);
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to add photos to a memory');
    }
  }
}
