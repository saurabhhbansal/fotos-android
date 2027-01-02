import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/connectivity_api.g.dart',
    swiftOut: 'ios/Runner/Connectivity/Connectivity.g.swift',
    swiftOptions: SwiftOptions(includeErrorClass: false),
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/connectivity/Connectivity.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.connectivity'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
enum NetworkCapability {
  cellular,
  wifi,
  vpn,
  unmetered,

  /// Data Saver is on, and this network is one it counts for
  dataSaver,
}

enum PhoneChange { network, power, photos }

/// What Android itself does to save battery
class PhoneLimits {
  const PhoneLimits({required this.isPowerSaving, required this.isBackgroundRestricted});

  final bool isPowerSaving;
  final bool isBackgroundRestricted;
}

/// How an earlier run of the app ended, as Android keeps it
class AppExit {
  const AppExit({required this.at, required this.reason, this.note});

  /// In milliseconds since 1970
  final int at;
  final String reason;
  final String? note;
}

/// Android tells the open app
@FlutterApi()
abstract class PhoneEvents {
  void onChanged(PhoneChange change);
}

@HostApi()
abstract class ConnectivityApi {
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  List<NetworkCapability> getCapabilities();

  PhoneLimits getLimits();

  /// The ends of earlier runs after [since] (milliseconds since 1970), the oldest first
  List<AppExit> exits(int since);

  /// `PhoneEvents` from now on, for as long as this app is open. For the open app only.
  void watch();
}
