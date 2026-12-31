import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/timeline/multiselect.provider.dart';
import 'package:immich_mobile/services/keep_awake.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:logging/logging.dart';

/// The same for the photos chosen in a timeline. They stay chosen when nothing came of it.
Future<void> addSelectionToAlbum(BuildContext context, WidgetRef ref, RemoteAlbum album) async {
  final selection = ref.read(multiSelectProvider.notifier);
  final isDone = await addToAlbum(context, ref, album, ref.read(multiSelectProvider).selectedAssets);
  if (isDone && context.mounted) {
    selection.reset();
  }
}

/// Puts photos into an album and says what came of it. For one that is shared it shows how far it is, as copies are made
/// for it in Drime. true: at least one is in the album, or waits for its backup to join it
Future<bool> addToAlbum(BuildContext context, WidgetRef ref, RemoteAlbum album, Iterable<BaseAsset> assets) async {
  final total = assets.length;
  if (total == 0) {
    return false;
  }
  final t = context.t;
  final albums = ref.read(remoteAlbumProvider.notifier);
  final isShared = SharedAlbums.isId(album.id);
  final messenger = isShared ? ScaffoldMessenger.maybeOf(context) : null;
  final at = ValueNotifier(0);
  final need = Object();
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? bar;
  void tell(String text, ToastType type) {
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(text)));
    } else if (context.mounted) {
      ImmichToast.show(context: context, msg: text, toastType: type);
    }
  }

  if (messenger != null) {
    KeepAwake.set(need, isOn: true);
    bar = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(days: 1),
        content: ValueListenableBuilder(
          valueListenable: at,
          builder: (_, done, _) => Text(
            total == 1 ? t.share_album_adding : t.share_album_adding_of(number: done + 1 > total ? total : done + 1, total: total),
          ),
        ),
      ),
    );
  }
  AddedToAlbum? result;
  String? problem;
  try {
    result = await albums.addToAlbum(album.id, assets, progress: (done, _) => at.value = done);
  } on DrimeException catch (error) {
    problem = error.message;
  } catch (error, stack) {
    Logger('AddToAlbum').severe('Could not add photos to an album', error, stack);
    problem = t.scaffold_body_error_occurred;
  } finally {
    KeepAwake.set(need, isOn: false);
    bar?.close();
  }
  if (result == null) {
    tell(problem!, ToastType.error);
    return false;
  }
  if (isShared) {
    final isComplete = result.failed + result.notBackedUp == 0;
    tell(
      isComplete
          ? t.assets_added_to_album_count(count: result.added)
          : [
              t.share_album_added_of(done: result.added, total: total),
              if (result.notBackedUp > 0) t.share_album_not_backed_up(count: result.notBackedUp),
              ?result.reason,
            ].join(' '),
      isComplete ? ToastType.success : ToastType.error,
    );
  } else if (result.waiting > 0) {
    tell(t.add_to_album_waiting(album: album.name, count: result.waiting), ToastType.info);
  } else if (result.added > 0) {
    tell(
      result.failed > 0
          ? t.share_album_added_of(done: result.added, total: total)
          : t.add_to_album_bottom_sheet_added(album: album.name),
      result.failed > 0 ? ToastType.error : ToastType.success,
    );
  } else if (result.failed > 0) {
    tell(t.assets_cannot_be_added_to_album_count(count: result.failed), ToastType.error);
  } else {
    tell(t.add_to_album_bottom_sheet_already_exists(album: album.name), ToastType.info);
  }
  return result.added + result.waiting > 0;
}
