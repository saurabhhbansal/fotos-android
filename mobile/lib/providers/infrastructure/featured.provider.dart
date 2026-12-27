import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

final featuredProvider = FutureProvider.autoDispose<List<RemoteAsset>>((ref) async {
  final repository = ref.watch(driftProvider).remoteAssetRepository;
  return repository.getVisible(await DrimeService.instance.featured());
});
