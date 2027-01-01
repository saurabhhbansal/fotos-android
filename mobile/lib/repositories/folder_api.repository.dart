import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/asset_extensions.dart';
import 'package:immich_mobile/providers/api.provider.dart';
import 'package:immich_mobile/repositories/api.repository.dart';
import 'package:openapi/api.dart';

final folderApiRepositoryProvider = Provider((ref) => FolderApiRepository(ref.watch(apiServiceProvider).viewApi));

class FolderApiRepository extends ApiRepository {
  final ViewsApi _api;

  FolderApiRepository(this._api);

  Future<List<String>> getAllUniquePaths() async => await _api.getUniqueOriginalPaths() ?? [];

  Future<List<RemoteAssetExif>> getAssetsForPath(String? path) async {
    final list = await _api.getAssetsByOriginalPath(path ?? '/');
    return list?.map((e) => e.toDtoWithExif()).toList() ?? [];
  }
}
