import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/utils/timezone.dart';
import 'package:immich_mobile/widgets/common/date_time_picker.dart';

/// `first`: the picker starts at its date
typedef _State = ({List<String> assetIds, RemoteAsset first});

final _stateProvider = Provider.family.autoDispose<_State?, ActionSource>((ref, source) {
  final assets = ref.watch(ownedAssetsActionProvider(source));
  if (assets.isEmpty) {
    return null;
  }

  return (assetIds: assets.map((asset) => asset.id).toList(growable: false), first: assets.first);
}, dependencies: [ownedAssetsActionProvider]);

class EditDateTimeAction extends AssetActionBuilder {
  const EditDateTimeAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    if (!ref.watch(_stateProvider(source).select((state) => state != null))) {
      return null;
    }

    return .new(
      icon: Icons.edit_calendar_outlined,
      label: context.t.control_bottom_app_bar_edit_time,
      onAction: () => _edit(context, ref),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final state = ref.read(_stateProvider(source));
    if (state == null) {
      return;
    }

    final (:assetIds, :first) = state;
    final remoteAssetRepository = ref.read(driftProvider).remoteAssetRepository;
    final clearSelection = ref.read(clearSelectionProvider(source));

    try {
      final exif = await remoteAssetRepository.watchExif(first.id).first;

      // Prefer the EXIF timezone, so the picker opens on what the asset actually shows.
      final (initialDate, offset) = resolveAssetDateTime(first, exif);
      if (!context.mounted) {
        return;
      }

      final picked = await showDateTimePicker(
        context: context,
        initialDateTime: initialDate,
        initialTZ: exif?.dateTimeOriginal == null ? null : exif!.timeZone,
        initialTZOffset: offset,
        count: assetIds.length,
      );
      if (picked == null || !context.mounted) {
        return;
      }

      if (assetIds.length == 1) {
        await saveDateTime(context, ref, assetIds, picked);
      } else {
        await saveDateShift(context, ref, assetIds, minutesBetween(initialDate, picked));
      }
      clearSelection();
    } catch (error, stack) {
      handleError(error, stack: stack, description: "Failed to update the date and time for assets");
    }
  }
}

/// How far the picked time is from the one the picker started with, both as the clock shows them: the picker knows no
/// seconds.
@visibleForTesting
int minutesBetween(DateTime shown, String picked) {
  final to = DateTime.parse('${picked.substring(0, 16)}:00Z');
  return to.difference(DateTime.utc(shown.year, shown.month, shown.day, shown.hour, shown.minute)).inMinutes;
}

/// Several photos keep their distance to each other: all of them move by the same number of minutes.
@visibleForTesting
Future<void> saveDateShift(BuildContext context, WidgetRef ref, List<String> assetIds, int minutes) async {
  if (minutes == 0) {
    return;
  }
  final message = context.t.edit_date_and_time_action_prompt(count: assetIds.length);
  final toastService = ref.read(toastServiceProvider);

  await ref.read(assetServiceProvider).moveDates(assetIds, minutes);
  toastService.success(message);
}

@visibleForTesting
Future<void> saveDateTime(BuildContext context, WidgetRef ref, List<String> assetIds, String dateTime) async {
  final message = context.t.edit_date_and_time_action_prompt(count: assetIds.length);
  final toastService = ref.read(toastServiceProvider);

  await ref.read(assetServiceProvider).update(assetIds, dateTime: .some(dateTime));
  toastService.success(message);
}
