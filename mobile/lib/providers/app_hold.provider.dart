import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/app_hold.service.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';

final appHoldProvider = Provider<AppHold>((ref) {
  final hold = AppHold(ref.watch(backgroundWorkerFgServiceProvider));
  // the button in the notification
  if (CurrentPlatform.isAndroid) {
    BackupHoldFlutterApi.setUp(hold);
    ref.onDispose(() => BackupHoldFlutterApi.setUp(null));
  }
  return hold;
});
