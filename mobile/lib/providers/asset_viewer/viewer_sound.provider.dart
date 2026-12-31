import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/playback_api.g.dart';
import 'package:logging/logging.dart';

final playbackApiProvider = Provider<PlaybackApi>((_) => PlaybackApi());

/// Whether the videos of the viewer are muted. They are at first; what the person chooses holds for the next videos, until
/// the viewer is closed.
final viewerMutedProvider = StateNotifierProvider.autoDispose<ViewerSound, bool>(
  (ref) => ViewerSound(ref.watch(playbackApiProvider)),
);

class ViewerSound extends StateNotifier<bool> implements PlaybackEvents {
  static final _log = Logger('ViewerSound');

  final PlaybackApi _phone;
  int? _volume;
  bool _isAudible = false;
  void Function()? _pause;

  ViewerSound(this._phone) : super(true) {
    PlaybackEvents.setUp(this);
    _tell(() => _phone.followVolume(true));
  }

  @override
  void dispose() {
    PlaybackEvents.setUp(null);
    _tell(() => _phone.followVolume(false));
    if (_isAudible) {
      _tell(() => _phone.setAudible(false));
    }
    super.dispose();
  }

  void toggle() => state = !state;

  /// A video plays with its sound now, or none does any more. Until then the music of other apps goes on. [pause] stops it
  /// when something more important wants to be heard.
  void setAudible(bool isAudible, {void Function()? pause}) {
    _pause = pause;
    if (_isAudible == isAudible) {
      return;
    }
    _isAudible = isAudible;
    _tell(() => _phone.setAudible(isAudible));
  }

  static void _tell(Future<void> Function() call) {
    unawaited(
      call().catchError((Object error, StackTrace stack) => _log.warning('No say over the sound', error, stack)),
    );
  }

  @override
  void volume(int volume) {
    final before = _volume;
    _volume = volume;
    if (before != null && before != volume) {
      state = isMutedAfter(volume, before, wasMuted: state);
    }
  }

  /// Only more volume turns the sound on. Less of it, above zero, changes nothing for somebody who muted the video.
  static bool isMutedAfter(int volume, int before, {required bool wasMuted}) =>
      volume == 0 || (volume <= before && wasMuted);

  @override
  void interrupted() => _pause?.call();
}
