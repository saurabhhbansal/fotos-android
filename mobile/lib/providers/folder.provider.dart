import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/models/folder/root_folder.model.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/services/folder.service.dart';
import 'package:logging/logging.dart';

class FolderStructureNotifier extends StateNotifier<AsyncValue<RootFolder>> {
  final FolderService _folderService;
  final Logger _log = Logger("FolderStructureNotifier");

  FolderStructureNotifier(this._folderService) : super(const AsyncLoading());

  RootFolder? get current => state.valueOrNull;

  Future<void> fetchFolders(SortOrder order) async {
    try {
      final folders = await _folderService.getFolderStructure(order);
      state = AsyncData(folders);
    } catch (e, stack) {
      _log.severe("Failed to build folder structure", e, stack);
      state = AsyncError(e, stack);
    }
  }
}

final folderStructureProvider = StateNotifierProvider<FolderStructureNotifier, AsyncValue<RootFolder>>((ref) {
  return FolderStructureNotifier(ref.watch(folderServiceProvider));
});

typedef FolderView = ({RootFolder folder, SortOrder order});

/// The photos of a folder: read anew each time the folder is opened, and what is hidden or deleted meanwhile leaves the
/// list at once.
final folderAssetsProvider = StreamProvider.autoDispose.family<List<RemoteAssetExif>, FolderView>((ref, view) async* {
  final assets = ref.watch(driftProvider).remoteAssetRepository;
  final found = await ref.watch(folderServiceProvider).getFolderAssets(view.folder, view.order);
  yield* assets
      .watchShown([for (final asset in found) asset.id])
      .map((shown) => found.where((asset) => shown.contains(asset.id)).toList(growable: false));
});
