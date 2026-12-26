import 'package:auto_route/auto_route.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/bottom_sheet/local_album_bottom_sheet.widget.dart';
import 'package:immich_mobile/presentation/widgets/remote_album/album_option.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

@RoutePage()
class LocalTimelinePage extends StatelessWidget {
  final LocalAlbum album;

  const LocalTimelinePage({super.key, required this.album});

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        timelineServiceProvider.overrideWith((ref) {
          final timelineService = ref.watch(timelineFactoryProvider).localAlbum(albumId: album.id);
          ref.onDispose(timelineService.dispose);
          return timelineService;
        }),
      ],
      child: Timeline(
        appBar: MesmerizingSliverAppBar(
          title: album.name,
          menuBuilder: (iconColor, iconShadows) =>
              _LocalAlbumMenu(album: album, iconColor: iconColor, iconShadows: iconShadows),
        ),
        bottomSheet: const LocalAlbumBottomSheet(),
        showStorageIndicator: true,
      ),
    );
  }
}

class _LocalAlbumMenu extends ConsumerWidget {
  final LocalAlbum album;
  final Color? iconColor;
  final List<Shadow> iconShadows;

  const _LocalAlbumMenu({required this.album, required this.iconColor, required this.iconShadows});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(localAlbumProvider).valueOrNull;
    final isExcluded = albums == null
        ? album.isExcludedFromTimeline
        : albums.any((other) => other.id == album.id && other.isExcludedFromTimeline);

    Future<void> toggleExcludedFromTimeline() async {
      await ref.read(driftProvider).localAlbumRepository.setExcludedFromTimeline(album.id, !isExcluded);
      if (!context.mounted) {
        return;
      }

      ImmichToast.show(
        context: context,
        msg: isExcluded ? context.t.album_included_in_all_photos : context.t.album_excluded_from_all_photos,
      );
    }

    return RemoteAlbumOption(
      iconColor: iconColor,
      iconShadows: iconShadows,
      onToggleExcludedFromTimeline: toggleExcludedFromTimeline,
      isExcludedFromTimeline: isExcluded,
    );
  }
}
