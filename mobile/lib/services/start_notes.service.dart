import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/services/crash_ask.service.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';

final _log = Logger('Start');

/// The ends that are crashes, as `ConnectivityApiImpl.kt` names them (an end for lack of memory is Android's everyday)
const _crashes = {'crashed', 'crashed in native code', 'did not answer', 'did not start'};

/// Which app on which phone: "Fotos 1.0 (3), Google Pixel 9, Android 15 (35)"
Future<String> appAndPhone() async {
  final app = await PackageInfo.fromPlatform();
  var phone = Platform.operatingSystemVersion;
  if (Platform.isAndroid) {
    final info = await DeviceInfoPlugin().androidInfo;
    phone = '${info.manufacturer} ${info.model}, Android ${info.version.release} (${info.version.sdkInt})';
  }
  return 'Fotos ${app.version} (${app.buildNumber}), $phone';
}

/// Notes in the log what started, and how earlier runs ended: a crash in native code, a freeze or an end for lack of
/// memory leaves no line of its own. Each end is noted once.
Future<void> noteStart(ConnectivityApi phone) async {
  try {
    _log.info('Started: ${await appAndPhone()}');
    final exits = await phone.exits(Store.tryGet(StoreKey.exitsNotedAt) ?? 0);
    for (final exit in exits) {
      final at = DateTime.fromMillisecondsSinceEpoch(exit.at).toIso8601String();
      final note = '$at: an earlier run ${exit.reason}${exit.note == null ? '' : ' (${exit.note})'}';
      // (being swiped away is nothing that went wrong)
      exit.reason == 'ended by the person' ? _log.info(note) : _log.warning(note);
    }
    if (exits.isNotEmpty) {
      await Store.put(StoreKey.exitsNotedAt, exits.last.at);
    }
    final crash = exits.where((exit) => _crashes.contains(exit.reason)).lastOrNull;
    if (crash != null) {
      await CrashAsk.crashed(DateTime.fromMillisecondsSinceEpoch(crash.at), crash.reason);
    }
  } catch (error, stack) {
    _log.warning('How earlier runs ended is not known', error, stack);
  }
}
