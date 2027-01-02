import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/background_worker_api.g.dart',
    swiftOut: 'ios/Runner/Background/BackgroundWorker.g.swift',
    swiftOptions: SwiftOptions(includeErrorClass: false),
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/background/BackgroundWorker.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.background'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
class BackgroundWorkerSettings {
  final bool requiresCharging;
  final int minimumDelaySeconds;

  const BackgroundWorkerSettings({required this.requiresCharging, required this.minimumDelaySeconds});
}

@HostApi()
abstract class BackgroundWorkerFgHostApi {
  /// Plans the work in the background. Without a backup only the pictures are looked at, on the charger.
  void enable(bool isBackupOn);

  void saveNotificationMessage(String title, String body, String stopLabel);

  void configure(BackgroundWorkerSettings settings);

  void disable();

  // iOS Only: true when the OS started the process in the background for one of its background tasks
  bool wasLaunchedInBackground();

  // Android only, all below: the backup in the app begins. [isAsked]: somebody started it with a tap.
  void backupBegan(bool isAsked, int left);

  void backupProgress(String text, int done, int total);

  void backupEnded();

  // Originals come back from Drime: like a backup somebody started, but the notification says this. It moves on with
  // backupProgress and ends with backupEnded.
  void restoreBegan(String title, String stopLabel);

  // The app was left while there is something to back up
  void backUpAfterLeaving();

  bool isCharging();
}

@HostApi()
abstract class BackgroundWorkerBgHostApi {
  // Called from the background flutter engine when it has bootstrapped and established the
  // required platform channels to notify the native side to start the background upload
  void onInitialized();

  // Android only: what is being sent, for the notification of this run
  void showProgress(String text, int done, int total);

  // Called from the background flutter engine to request the native side to cleanup
  void close();
}

/// How a run in the background ended
enum BackgroundRun {
  done,

  /// Something failed that is worth another try soon
  retry,

  /// Only the time was up: go on right away
  more,
}

@FlutterApi()
abstract class BackupHoldFlutterApi {
  // The button in the notification of what goes on after the app was left
  void onStop();
}

@FlutterApi()
abstract class BackgroundWorkerFlutterApi {
  // iOS Only: Called when the iOS background upload is triggered
  @async
  void onIosUpload(bool isRefresh, int? maxSeconds);

  // Android Only: Called when the Android background upload is triggered
  @async
  BackgroundRun onAndroidUpload(int? maxMinutes);

  // Android only: time to look at pictures, on the charger
  @async
  BackgroundRun onAndroidLook(int maxMinutes);

  @async
  void cancel();
}
