import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/common/large_leading_tile.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';

/// Whose album it is, and whether other people see it
String albumOwnerLabel(BuildContext context, RemoteAlbum album, {required bool isOwner}) => switch (isOwner) {
  false => context.t.shared_by_user(user: album.ownerName),
  true when SharedAlbums.isId(album.id) => context.t.shared_by_you,
  true => context.t.owned,
};

class AlbumTile extends ConsumerWidget {
  const AlbumTile({super.key, required this.album, required this.isOwner, this.onAlbumSelected, this.onLongPress});

  final RemoteAlbum album;
  final bool isOwner;
  final Function(RemoteAlbum)? onAlbumSelected;
  final void Function(RemoteAlbum)? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albumThumbnailAsset = ref.watch(assetServiceProvider).getRemoteAsset(album.thumbnailAssetId ?? "");

    return LargeLeadingTile(
      title: Text(
        album.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: context.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        '${context.t.items_count(count: album.assetCount)} • ${albumOwnerLabel(context, album, isOwner: isOwner)}',
        overflow: TextOverflow.ellipsis,
        style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
      ),
      onTap: () => onAlbumSelected?.call(album),
      onLongPress: onLongPress == null ? null : () => onLongPress!(album),
      leadingPadding: const EdgeInsets.only(right: 16),
      leading: Stack(
        children: [
          FutureBuilder(
            future: albumThumbnailAsset,
            builder: (context, snapshot) {
              return snapshot.hasData && snapshot.data != null
                  ? ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(15)),
                      child: SizedBox(
                        width: 80,
                        height: 80,
                        child: Thumbnail.remote(
                          remoteId: album.thumbnailAssetId!,
                          thumbhash: snapshot.data!.thumbHash ?? "",
                        ),
                      ),
                    )
                  : SizedBox(
                      width: 80,
                      height: 80,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: context.colorScheme.surfaceContainer,
                          borderRadius: const BorderRadius.all(Radius.circular(16)),
                          border: Border.all(color: context.colorScheme.outline.withAlpha(50), width: 1),
                        ),
                        child: const Icon(Icons.photo_album_rounded, size: 24, color: Colors.grey),
                      ),
                    );
            },
          ),
          if (album.isPinned)
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: context.colorScheme.surface,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 4, offset: const Offset(0, 1)),
                  ],
                ),
                child: Icon(Icons.push_pin, size: 14, color: context.primaryColor),
              ),
            ),
        ],
      ),
    );
  }
}
