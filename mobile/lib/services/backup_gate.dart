import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';

/// What the backup waits for
enum BackupWait { paused, connection, charger, wifi }

final backupGateProvider = Provider(
  (ref) => BackupGate(ref.watch(connectivityApiProvider), isCharging: BackgroundWorkerFgHostApi().isCharging),
);

/// Whether the backup may send now, as `BackupEngine.blocked` of the iPhone app. Asked before each file, so that a run
/// never goes on over mobile data or on the battery when it should not.
class BackupGate {
  final ConnectivityApi _network;
  final Future<bool> Function() _isCharging;

  const BackupGate(this._network, {required this._isCharging});

  static BackupConfig get _config => SettingsRepository.instance.appConfig.backup;

  /// What holds up everything
  Future<BackupWait?> waitsFor() async {
    if (isPaused) {
      return .paused;
    }
    if (_config.requireCharging && !await _isCharging()) {
      return .charger;
    }
    return (await _network.getCapabilities()).isEmpty ? .connection : null;
  }

  static bool get isPaused => _config.pausedUntil?.isAfter(DateTime.now()) ?? false;

  /// Whether this one may go over the network there is now
  Future<bool> lets(LocalAsset asset) async => (await letter())(asset);

  /// [lets] for many: the network is asked for once.
  Future<bool Function(LocalAsset asset)> letter() async {
    final network = await _network.getCapabilities();
    return (asset) => network.isUnmetered || !network.isSavingData && !requiresWiFi(asset);
  }

  static bool requiresWiFi(LocalAsset asset) =>
      asset.isVideo ? !_config.useCellularForVideos : !_config.useCellularForPhotos;
}
