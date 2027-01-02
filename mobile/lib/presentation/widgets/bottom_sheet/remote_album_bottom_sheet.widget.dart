import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/asset_debug.action.dart';
import 'package:immich_mobile/presentation/actions/delete.action.dart';
import 'package:immich_mobile/presentation/actions/download.action.dart';
import 'package:immich_mobile/presentation/actions/edit_datetime.action.dart';
import 'package:immich_mobile/presentation/actions/edit_location.action.dart';
import 'package:immich_mobile/presentation/actions/favorite.action.dart';
import 'package:immich_mobile/presentation/actions/lock.action.dart';
import 'package:immich_mobile/presentation/actions/remove_from_album.action.dart';
import 'package:immich_mobile/presentation/actions/set_album_cover.action.dart';
import 'package:immich_mobile/presentation/actions/share.action.dart';
import 'package:immich_mobile/presentation/actions/unstack.action.dart';
import 'package:immich_mobile/presentation/widgets/album/add_to_album.dart';
import 'package:immich_mobile/presentation/widgets/album/album_selector.widget.dart';
import 'package:immich_mobile/presentation/widgets/bottom_sheet/base_bottom_sheet.widget.dart';
import 'package:immich_mobile/providers/infrastructure/remote_album.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';

class RemoteAlbumBottomSheet extends ConsumerStatefulWidget {
  final RemoteAlbum album;
  const RemoteAlbumBottomSheet({super.key, required this.album});

  @override
  ConsumerState<RemoteAlbumBottomSheet> createState() => _RemoteAlbumBottomSheetState();
}

class _RemoteAlbumBottomSheetState extends ConsumerState<RemoteAlbumBottomSheet> {
  late DraggableScrollableController sheetController;

  @override
  void initState() {
    super.initState();
    sheetController = DraggableScrollableController();
  }

  @override
  void dispose() {
    sheetController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // (a shared album holds copies, which are only taken out of it)
    final ownsAlbum = ref.watch(currentUserProvider)?.id == widget.album.ownerId && !SharedAlbums.isId(widget.album.id);
    final canEdit = ref.watch(canEditAlbumProvider(widget.album.id)).valueOrNull ?? false;

    Future<void> add(RemoteAlbum album) => addSelectionToAlbum(context, ref, album);

    Future<void> onKeyboardExpand() {
      return sheetController.animateTo(0.85, duration: const Duration(milliseconds: 200), curve: Curves.easeInOut);
    }

    return BaseBottomSheet(
      controller: sheetController,
      initialChildSize: 0.22,
      minChildSize: 0.22,
      maxChildSize: 0.85,
      shouldCloseOnMinExtent: false,
      actions: <ActionColumnButton>[
        const .new(action: AssetDebugAction(source: .timeline)),
        const .new(action: ShareAction(source: .timeline)),
        const .new(action: ShareOptionsAction(source: .timeline)),

        if (ownsAlbum) ...const [.new(action: FavoriteAction(source: .timeline))],
        const .new(action: DownloadAction(source: .timeline)),
        if (ownsAlbum) ...const [
          .new(action: DeleteAction(source: .timeline)),
          .new(action: EditDateTimeAction(source: .timeline)),
          .new(action: EditLocationAction(source: .timeline)),
          .new(action: LockAction(source: .timeline)),
          .new(action: UnstackAction(source: .timeline)),
        ],
        const .new(action: CleanupLocalAction(source: .timeline)),
        if (canEdit)
          ActionColumnButton(
            action: RemoveFromAlbumAction(source: .timeline, albumId: widget.album.id),
          ),
        if (ownsAlbum)
          ActionColumnButton(
            action: SetAlbumCoverAction(source: .timeline, albumId: widget.album.id),
          ),
      ],
      slivers: ownsAlbum
          ? [
              const AddToAlbumHeader(),
              AlbumSelector.forAdding(onAlbumSelected: add, onKeyboardExpanded: onKeyboardExpand),
            ]
          : null,
    );
  }
}
