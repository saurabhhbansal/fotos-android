import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Why the motion of a photo plays, which says how
enum MotionPlayback {
  /// By itself, once and without sound, when the photo comes to rest
  glance,

  /// While a finger rests on the photo: over and over, with sound
  held,

  /// With the button: once, with sound
  started,
}

/// null: the photo on the screen is still
final motionPlaybackProvider = StateProvider<MotionPlayback?>((ref) => null);
