import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/models/view_intent/view_intent_payload.extension.dart';
import 'package:immich_mobile/platform/view_intent_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/services/view_intent.service.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart';

class ViewIntentResolvedAsset {
  final BaseAsset asset;
  final TimelineService timelineService;

  final String? viewIntentFilePath;

  const ViewIntentResolvedAsset({required this.asset, required this.timelineService, this.viewIntentFilePath});
}

final viewIntentAssetResolverProvider = Provider<ViewIntentAssetResolver>(
  (ref) => ViewIntentAssetResolver(
    localAssetRepository: ref.read(driftProvider).localAssetRepository,
    timelineFactory: ref.read(timelineFactoryProvider),
    copyViewedFile: ref.read(viewIntentServiceProvider).copyViewedFile,
  ),
);

class ViewIntentAssetResolver {
  final LocalAssetRepository _localAssetRepository;
  final TimelineFactory _timelineFactory;
  final Future<String?> Function(String uri, String mimeType) _copyViewedFile;
  static final Logger _logger = Logger('ViewIntentAssetResolver');

  const ViewIntentAssetResolver({
    required this._localAssetRepository,
    required this._timelineFactory,
    required this._copyViewedFile,
  });

  Future<ViewIntentResolvedAsset> resolve(ViewIntentPayload attachment) async {
    final localAssetId = attachment.localAssetId;
    _logger.fine('resolve start, localAssetId=$localAssetId, mimeType=${attachment.mimeType}');

    final localAsset = localAssetId != null ? await _localAssetRepository.getById(localAssetId) : null;
    // one the app has not listed yet is shown from a copy of the file
    final path = localAsset == null ? await _pathOf(attachment) : null;
    final asset = localAsset ?? _toTransientAsset(attachment, path);

    return ViewIntentResolvedAsset(
      asset: asset,
      timelineService: _timelineFactory.fromAssets([asset], TimelineOrigin.deepLink),
      viewIntentFilePath: path,
    );
  }

  Future<String?> _pathOf(ViewIntentPayload attachment) async {
    final uri = attachment.uri;
    final path = attachment.path ?? (uri == null ? null : await _copyViewedFile(uri, attachment.mimeType));
    if (path == null && attachment.localAssetId == null) {
      throw StateError('ViewIntent resolution requires either a localAssetId or a readable file.');
    }
    return path;
  }

  LocalAsset _toTransientAsset(ViewIntentPayload attachment, String? path) {
    final now = DateTime.now();
    final name = path == null || attachment.name != null ? attachment.fileName : basename(path);
    final id = attachment.localAssetId;
    if (id == null) {
      return ViewedFile(
        path: path!,
        name: name,
        type: attachment.isVideo ? AssetType.video : AssetType.image,
        createdAt: now,
        updatedAt: now,
        playbackStyle: attachment.playbackStyle,
      );
    }
    return LocalAsset(
      id: id,
      name: name,
      type: attachment.isVideo ? AssetType.video : AssetType.image,
      createdAt: now,
      updatedAt: now,
      isEdited: false,
      playbackStyle: attachment.playbackStyle,
    );
  }
}
