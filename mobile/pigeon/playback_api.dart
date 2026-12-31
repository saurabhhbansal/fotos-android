import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/playback_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/playback/Playback.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.playback'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
@HostApi()
abstract class PlaybackApi {
  /// While [isOn], [PlaybackEvents.volume] tells the volume of the phone for media, once at the start and then whenever it
  /// changes.
  void followVolume(bool isOn);

  /// A video is heard: other apps stop their music, and go on with it afterwards.
  void setAudible(bool isAudible);
}

@FlutterApi()
abstract class PlaybackEvents {
  void volume(int volume);

  /// A call, or another app that plays something now
  void interrupted();
}
