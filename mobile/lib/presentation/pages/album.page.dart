import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/album/album_folders.widget.dart';
import 'package:immich_mobile/presentation/widgets/album/album_selector.widget.dart';
import 'package:immich_mobile/providers/album_talk.provider.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/shared_albums.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/immich_sliver_app_bar.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:immich_mobile/widgets/sharing/shared_invitations.dart';

@RoutePage()
class AlbumsPage extends ConsumerStatefulWidget {
  const AlbumsPage({super.key});

  @override
  ConsumerState<AlbumsPage> createState() => _AlbumsPageState();
}

class _AlbumsPageState extends ConsumerState<AlbumsPage> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(refreshSharedAlbums(ref));
  }

  Future<void> onRefresh() async {
    final problem = await refreshSharedAlbums(ref, force: true);
    await ref.read(remoteAlbumProvider.notifier).refresh();
    if (problem != null && mounted) {
      ImmichToast.show(context: context, msg: problem, toastType: ToastType.error);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final albumCount = ref.watch(remoteAlbumProvider.select((state) => state.albums.length));
    final hasShared = ref.watch(remoteAlbumProvider.select((state) => state.albums.any(canTalk)));
    final showScrollbar = albumCount > 20;

    final scrollView = CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        ImmichSliverAppBar(
          snap: false,
          floating: false,
          pinned: true,
          actions: [
            if (hasShared)
              IconButton(
                tooltip: context.t.activity,
                onPressed: () => context.pushRoute(ActivitiesRoute()),
                icon: const Icon(Icons.notifications_none_rounded),
              ),
            PopupMenuButton<VoidCallback>(
              tooltip: context.t.create,
              icon: const Icon(Icons.add_rounded),
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: () => unawaited(context.pushRoute(CreateAlbumRoute())),
                  child: Text(context.t.new_album),
                ),
                if (DrimeService.isRunning) ...[
                  PopupMenuItem(
                    value: () => unawaited(context.pushRoute(CreateAlbumRoute(isShared: true))),
                    child: Text(context.t.new_shared_album),
                  ),
                  PopupMenuItem(
                    value: () => unawaited(context.pushRoute(SmartAlbumEditRoute())),
                    child: Text(context.t.new_smart_album),
                  ),
                ],
                PopupMenuItem(
                  value: () => unawaited(newAlbumFolder(context, ref)),
                  child: Text(context.t.new_album_folder),
                ),
              ],
            ),
            if (ref.watch(sharedHiddenProvider).valueOrNull?.hidden.isNotEmpty ?? false)
              PopupMenuButton<void>(
                itemBuilder: (_) => [
                  PopupMenuItem(
                    onTap: () => unawaited(
                      Navigator.of(
                        context,
                        rootNavigator: true,
                      ).push(MaterialPageRoute<void>(builder: (_) => const SharedHiddenPage())),
                    ),
                    child: Text(context.t.shared_hidden_title),
                  ),
                ],
              ),
          ],
          showUploadButton: false,
        ),
        const SliverToBoxAdapter(child: SharedInvitations()),
        AlbumSelector(
          onAlbumSelected: (album) {
            unawaited(context.router.push(RemoteAlbumRoute(album: album)));
          },
        ),
      ],
    );

    return RefreshIndicator(
      onRefresh: onRefresh,
      edgeOffset: 100,
      child: showScrollbar
          ? RawScrollbar(
              controller: _scrollController,
              interactive: true,
              thickness: 8,
              radius: const Radius.circular(4),
              thumbVisibility: false,
              thumbColor: context.colorScheme.primary,
              crossAxisMargin: 4,
              mainAxisMargin: 60,
              minThumbLength: 40,
              child: scrollView,
            )
          : scrollView,
    );
  }
}
