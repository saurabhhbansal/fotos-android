import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/album/album_talk.widget.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_viewer.page.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/providers/album_talk.provider.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/shared_albums.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';

/// Who added, liked and commented what in a shared [album], or who added what to all of them
@RoutePage()
class ActivitiesPage extends ConsumerWidget {
  final RemoteAlbum? album;

  const ActivitiesPage({super.key, this.album});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = album?.id;
    final events = ref.watch(albumEventsProvider(id));
    final talk = id == null ? null : ref.watch(albumTalkProvider(id)).valueOrNull;
    final rows = <(DateTime, Widget)>[
      for (final event in events.valueOrNull ?? const <AlbumEvent>[]) (event.at, _Event(event: event, album: album)),
      if (album case final album?)
        for (final update in albumUpdates(talk ?? const [])) (update.at, _Update(update: update, album: album)),
    ]..sort((a, b) => b.$1.compareTo(a.$1));

    Future<void> refresh() async {
      var problem = await refreshSharedAlbums(ref, force: true);
      if (id != null) {
        try {
          problem = await ref.read(albumTalkProvider(id).notifier).refresh() ?? problem;
        } catch (error) {
          problem = serverErrorMessage(error);
        }
      }
      ref.invalidate(albumEventsProvider(id));
      if (problem != null && context.mounted) {
        ImmichToast.show(context: context, msg: problem, toastType: ToastType.error);
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t.activity),
            if (album case final album?) Text(album.name, style: context.textTheme.bodySmall),
          ],
        ),
      ),
      body: RefreshIndicator(
        onRefresh: refresh,
        child: events.isLoading && rows.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
                physics: const AlwaysScrollableScrollPhysics(),
                itemCount: rows.isEmpty ? 1 : rows.length,
                separatorBuilder: (_, _) => const Divider(height: 24),
                itemBuilder: (context, index) => rows.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.only(top: 120, left: 24, right: 24),
                        child: Column(
                          children: [
                            Text(context.t.activity_empty, style: context.textTheme.titleMedium),
                            const SizedBox(height: 8),
                            Text(context.t.activity_empty_about, textAlign: TextAlign.center),
                          ],
                        ),
                      )
                    : rows[index].$2,
              ),
      ),
    );
  }
}

/// Opens [photos] at [index], with likes and comments
Future<void> _open(BuildContext context, WidgetRef ref, RemoteAlbum album, List<String> photos, int index) async {
  final service = ref.read(assetServiceProvider);
  final assets = [
    for (final photo in photos)
      if (await service.getRemoteAsset(photo) case final BaseAsset asset) asset,
  ];
  final at = assets.indexWhere((asset) => asset.remoteId == photos[index]);
  if (at < 0 || !context.mounted) {
    return;
  }
  AssetViewer.setAsset(ref, assets[at]);
  await context.pushRoute(
    AssetViewerRoute(
      initialIndex: at,
      timelineService: ref.read(timelineFactoryProvider).fromAssets(assets, TimelineOrigin.albumActivities),
      currentAlbum: album,
    ),
  );
}

class _Line extends StatelessWidget {
  final AlbumMate who;
  final String did;
  final DateTime at;

  const _Line({required this.who, required this.did, required this.at});

  @override
  Widget build(BuildContext context) => Row(
    children: [
      AlbumMateAvatar(who: who),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(
              TextSpan(
                text: mateName(context, who),
                style: context.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                children: [TextSpan(text: ' $did', style: context.textTheme.bodyLarge)],
              ),
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
            ),
            Text(at.timeAgo(), style: context.textTheme.bodySmall),
          ],
        ),
      ),
    ],
  );
}

class _Picture extends StatelessWidget {
  final String photo;
  final VoidCallback? onTap;
  final int more;

  const _Picture({required this.photo, this.onTap, this.more = 0});

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: const BorderRadius.all(Radius.circular(8)),
    child: AspectRatio(
      aspectRatio: 1,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: context.colorScheme.surfaceContainerHigh),
          Image(
            image: RemoteImageProvider.thumbnail(assetId: photo, thumbhash: ''),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
          if (more > 0)
            ColoredBox(
              color: Colors.black45,
              child: Center(
                child: Text('+$more', style: context.textTheme.titleLarge?.copyWith(color: Colors.white)),
              ),
            ),
          Material(
            color: Colors.transparent,
            child: InkWell(onTap: onTap),
          ),
        ],
      ),
    ),
  );
}

class _Event extends ConsumerWidget {
  static const _shown = 4;

  final AlbumEvent event;

  /// null: in the list of all albums, a tap opens the album
  final RemoteAlbum? album;

  const _Event({required this.event, required this.album});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = event.photos.length;
    final did = switch (event.videos) {
      0 => context.t.activity_added_photos(count: count),
      final videos when videos == count => context.t.activity_added_videos(count: count),
      _ => context.t.activity_added_items(count: count),
    };
    final album = this.album;

    void open(int index) {
      if (album != null) {
        unawaited(_open(context, ref, album, event.photos, index));
        return;
      }
      final all = ref.read(remoteAlbumProvider).albums;
      if (all.where((album) => album.id == event.album).firstOrNull case final album?) {
        unawaited(context.pushRoute(RemoteAlbumRoute(album: album)));
      }
    }

    return InkWell(
      onTap: album == null ? () => open(0) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Line(who: event.who, did: album == null ? '$did · ${event.albumName}' : did, at: event.at),
          const SizedBox(height: 10),
          Row(
            spacing: 4,
            children: [
              for (final (index, photo) in event.photos.take(_shown).indexed)
                Expanded(
                  child: _Picture(
                    photo: photo,
                    more: index == _shown - 1 ? count - _shown : 0,
                    onTap: () => open(index),
                  ),
                ),
              for (var i = count; i < _shown; i++) const Expanded(child: SizedBox.shrink()),
            ],
          ),
          if (album != null)
            Row(
              children: [
                AlbumLikeButton(album: album.id, photos: event.photos),
                if (count == 1) AlbumCommentsButton(album: album.id, photo: event.photos.single),
              ],
            ),
        ],
      ),
    );
  }
}

class _Update extends ConsumerWidget {
  final AlbumUpdate update;
  final RemoteAlbum album;

  const _Update({required this.update, required this.album});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(
    children: [
      Expanded(
        child: _Line(
          who: update.who,
          did: update.text == null
              ? context.t.activity_liked_items(count: update.photos.length)
              : context.t.activity_commented(text: update.text!),
          at: update.at,
        ),
      ),
      const SizedBox(width: 12),
      SizedBox(
        width: 56,
        child: _Picture(
          photo: update.photos.first,
          onTap: () => unawaited(
            update.text == null
                ? _open(context, ref, album, update.photos, 0)
                : showAlbumComments(context, album: album.id, photo: update.photos.first),
          ),
        ),
      ),
    ],
  );
}
