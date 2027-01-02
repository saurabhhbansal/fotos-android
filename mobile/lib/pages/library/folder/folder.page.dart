import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/models/folder/recursive_folder.model.dart';
import 'package:immich_mobile/models/folder/root_folder.model.dart';
import 'package:immich_mobile/pages/common/large_leading_tile.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_viewer.page.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/providers/folder.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:intl/intl.dart';

RecursiveFolder? _findFolderInStructure(RootFolder rootFolder, RecursiveFolder targetFolder) {
  for (final folder in rootFolder.subfolders) {
    if (targetFolder.path == '/' && folder.path.isEmpty && folder.name == targetFolder.name) {
      return folder;
    }

    if (folder.path == targetFolder.path && folder.name == targetFolder.name) {
      return folder;
    }

    if (folder.subfolders.isNotEmpty) {
      final found = _findFolderInStructure(folder, targetFolder);
      if (found != null) {
        return found;
      }
    }
  }
  return null;
}

@RoutePage()
class FolderPage extends HookConsumerWidget {
  final RecursiveFolder? folder;

  const FolderPage({super.key, this.folder});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final folderState = ref.watch(folderStructureProvider);
    final currentFolder = useState<RecursiveFolder?>(folder);
    final sortOrder = useState<SortOrder>(SortOrder.asc);

    useEffect(() {
      if (folder == null) {
        unawaited(ref.read(folderStructureProvider.notifier).fetchFolders(sortOrder.value));
      }
      return null;
    }, []);

    // Update current folder when root structure changes
    useEffect(() {
      if (folder != null && folderState.hasValue) {
        final updatedFolder = _findFolderInStructure(folderState.value!, folder!);
        if (updatedFolder != null) {
          currentFolder.value = updatedFolder;
        }
      }
      return null;
    }, [folderState]);

    void onToggleSortOrder() {
      final newOrder = sortOrder.value == SortOrder.asc ? SortOrder.desc : SortOrder.asc;

      unawaited(ref.read(folderStructureProvider.notifier).fetchFolders(newOrder));

      sortOrder.value = newOrder;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(currentFolder.value?.name ?? context.t.folders),
        elevation: 0,
        centerTitle: false,
        actions: [IconButton(tooltip: context.t.sort, icon: const Icon(Icons.swap_vert), onPressed: onToggleSortOrder)],
      ),
      body: folderState.when(
        data: (rootFolder) {
          if (folder == null) {
            return FolderContent(folder: rootFolder, sortOrder: sortOrder.value);
          } else {
            return FolderContent(folder: currentFolder.value, sortOrder: sortOrder.value);
          }
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stack) => _LoadError(
          message: context.t.failed_to_load_folder,
          onRetry: () => unawaited(ref.read(folderStructureProvider.notifier).fetchFolders(sortOrder.value)),
        ),
      ),
    );
  }
}

class FolderContent extends HookConsumerWidget {
  final RootFolder? folder;
  final SortOrder sortOrder;

  const FolderContent({super.key, this.folder, this.sortOrder = SortOrder.asc});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // tells the viewer that is opened from here how many are left
    // (closed by the hook)
    // ignore: close_sinks
    final counts = useStreamController<int>();
    final folder = this.folder;
    if (folder == null) {
      return Center(child: Text(context.t.folder_not_found));
    }

    final provider = folderAssetsProvider((folder: folder, order: sortOrder));
    final assets = ref.watch(provider);
    ref.listen(provider, (_, now) {
      if (now.valueOrNull case final shown?) {
        counts.add(shown.length);
      }
    });

    String getSubtitle(int subFolderCount) {
      if (subFolderCount > 0) {
        return "$subFolderCount ${context.t.folders}".toLowerCase();
      }

      if (subFolderCount == 1) {
        return "1 ${context.t.folder}".toLowerCase();
      }

      return "";
    }

    return Column(
      children: [
        FolderPath(currentFolder: folder),
        Expanded(
          child: assets.when(
            data: (folderAssets) {
              if (folder.subfolders.isEmpty && folderAssets.isEmpty) {
                return Center(child: Text(context.t.empty_folder));
              }

              return ListView(
                children: [
                  if (folder.subfolders.isNotEmpty)
                    ...folder.subfolders.map(
                      (subfolder) => LargeLeadingTile(
                        leading: Icon(Icons.folder, color: context.primaryColor, size: 48),
                        title: Text(
                          subfolder.name,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: context.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        subtitle: subfolder.subfolders.isNotEmpty
                            ? Text(
                                getSubtitle(subfolder.subfolders.length),
                                style: context.textTheme.bodyMedium?.copyWith(
                                  color: context.colorScheme.onSurfaceSecondary,
                                ),
                              )
                            : null,
                        onTap: () => context.pushRoute(FolderRoute(folder: subfolder)),
                      ),
                    ),
                  if (folderAssets.isNotEmpty)
                    ...folderAssets.mapIndexed(
                      (index, asset) => LargeLeadingTile(
                        onTap: () {
                          AssetViewer.setAsset(ref, asset);
                          unawaited(
                            context.pushRoute(
                              AssetViewerRoute(
                                initialIndex: index,
                                timelineService: ref
                                    .read(timelineFactoryProvider)
                                    .fromAssetStream(
                                      () => ref.read(provider).valueOrNull ?? const [],
                                      counts.stream,
                                      TimelineOrigin.folder,
                                    ),
                              ),
                            ),
                          );
                        },
                        leading: ClipRRect(
                          borderRadius: const BorderRadius.all(Radius.circular(15)),
                          child: SizedBox(width: 80, height: 80, child: ThumbnailTile(asset)),
                        ),
                        title: Text(
                          asset.name,
                          maxLines: 2,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: context.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          "${asset.exifInfo.fileSize != null ? "${formatBytes(asset.exifInfo.fileSize ?? 0)} • " : ""}${DateFormat.yMMMd(resolvedDateTimeLocale()).format(asset.createdAt.toLocal())}",
                          style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
                        ),
                      ),
                    ),
                ],
              );
            },
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, stack) =>
                _LoadError(message: context.t.failed_to_load_assets, onRetry: () => ref.invalidate(provider)),
          ),
        ),
      ],
    );
  }
}

/// What could not be read is no empty folder.
class _LoadError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _LoadError({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(message),
        const SizedBox(height: 12),
        FilledButton(onPressed: onRetry, child: Text(context.t.retry)),
      ],
    ),
  );
}

class FolderPath extends StatelessWidget {
  final RootFolder currentFolder;

  const FolderPath({super.key, required this.currentFolder});

  @override
  Widget build(BuildContext context) {
    if (currentFolder.path.isEmpty || currentFolder.path == '/') {
      return const SizedBox.shrink();
    }

    return Container(
      width: double.infinity,
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.start,
            children: [
              Text(
                currentFolder.path,
                style: TextStyle(
                  fontFamily: 'GoogleSansCode',
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: context.colorScheme.onSurface.withAlpha(175),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
