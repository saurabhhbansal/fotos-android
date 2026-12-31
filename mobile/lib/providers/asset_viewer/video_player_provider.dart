import 'dart:async';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/utils/slow_motion.dart';
import 'package:logging/logging.dart';
import 'package:native_video_player/native_video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

part 'video_player_provider.freezed.dart';

enum VideoPlaybackStatus { paused, playing, buffering, completed }

/// Why there is no moving picture
enum VideoTrouble {
  /// It plays from Drime, and there is no connection.
  needsConnection,

  /// The phone has the whole file and can't play it.
  format,

  /// The file could not be read or loaded.
  notLoaded,
}

@freezed
abstract class VideoPlayerState with _$VideoPlayerState {
  const factory VideoPlayerState({
    required Duration position,
    required Duration duration,
    required VideoPlaybackStatus status,
    VideoTrouble? trouble,
  }) = _VideoPlayerState;
}

const _defaultState = VideoPlayerState(
  position: Duration.zero,
  duration: Duration.zero,
  status: VideoPlaybackStatus.paused,
);

final videoPlayerProvider = StateNotifierProvider.autoDispose.family<VideoPlayerNotifier, VideoPlayerState, String>((
  ref,
  name,
) {
  return VideoPlayerNotifier();
});

class VideoPlayerNotifier extends StateNotifier<VideoPlayerState> {
  static final _log = Logger('VideoPlayerNotifier');

  VideoPlayerNotifier() : super(_defaultState);

  NativeVideoPlayerController? _controller;
  Timer? _bufferingTimer;
  Timer? _seekTimer;
  VideoPlaybackStatus? _holdStatus;
  bool _isLoading = false;
  double? _frameRate;
  SlowMotion? _slowMotion;
  double _speed = 1;

  /// The position and length told outside are those of the video as it is seen, with its slow part.
  Duration _seen(int milliseconds) =>
      Duration(milliseconds: ((_slowMotion?.play(milliseconds / 1000) ?? milliseconds / 1000) * 1000).round());

  int get _inFile {
    final seconds = state.position.inMilliseconds / 1000;
    return ((_slowMotion?.source(seconds) ?? seconds) * 1000).round();
  }

  /// Pictures a second, once that is known; many of them are slow motion.
  void setFrameRate(double? frameRate) {
    if (!mounted) {
      return;
    }
    _frameRate = frameRate;
    if (state.duration > Duration.zero) {
      onNativePlaybackReady();
    }
  }

  void _keepSpeed(int milliseconds) {
    final speed = _slowMotion?.speedAt(milliseconds / 1000) ?? 1;
    if (speed == _speed) {
      return;
    }
    _speed = speed;
    unawaited(
      _controller?.setPlaybackSpeed(speed).catchError((Object error) {
        _log.warning('No slow motion: $error');
        // It plays normally then.
        _frameRate = null;
        _slowMotion = null;
      }),
    );
  }

  @override
  void dispose() {
    _bufferingTimer?.cancel();
    _seekTimer?.cancel();
    unawaited(WakelockPlus.disable());
    _controller = null;

    super.dispose();
  }

  void attachController(NativeVideoPlayerController controller) {
    _controller = controller;
  }

  Future<void> load(VideoSource source) async {
    state = state.copyWith(status: VideoPlaybackStatus.paused, trouble: null);
    _startBufferingTimer();
    // The player is stopped before it gets another source. That is not the end of the video.
    _isLoading = true;
    try {
      await _controller?.loadVideoSource(source);
    } catch (e) {
      _log.severe('Error loading video source: $e');
    } finally {
      _isLoading = false;
    }
  }

  /// Something else is tried, which takes a while.
  void onWaiting() {
    if (!mounted) {
      return;
    }
    _bufferingTimer?.cancel();
    state = state.copyWith(status: VideoPlaybackStatus.buffering, trouble: null);
  }

  /// Nothing is loading any more, and nothing will play.
  void onTrouble(VideoTrouble? trouble) {
    if (!mounted) {
      return;
    }
    _holdStatus = null;
    onNativePlaybackEnded();
    state = state.copyWith(status: VideoPlaybackStatus.paused, trouble: trouble);
  }

  Future<void> pause() async {
    if (_controller == null) {
      return;
    }

    _bufferingTimer?.cancel();

    try {
      await _controller!.pause();
      await _flushSeek();
    } catch (e) {
      _log.severe('Error pausing video: $e');
    }
  }

  Future<void> play() async {
    if (_controller == null) {
      return;
    }

    try {
      await _flushSeek();
      await _controller!.play();
    } catch (e) {
      _log.severe('Error playing video: $e');
    }

    _startBufferingTimer();
  }

  Future<void> _flushSeek() async {
    final timer = _seekTimer;
    if (timer == null || !timer.isActive) {
      return;
    }

    timer.cancel();
    await _controller?.seekTo(_inFile);
  }

  void seekTo(Duration position) {
    if (_controller == null || state.position == position) {
      return;
    }

    state = state.copyWith(position: position);

    if (_seekTimer?.isActive ?? false) {
      return;
    }

    _seekTimer = Timer(const Duration(milliseconds: 150), () {
      unawaited(_controller?.seekTo(_inFile));
    });
  }

  void toggle() {
    _holdStatus = null;

    switch (state.status) {
      case VideoPlaybackStatus.paused:
        unawaited(play());
      case VideoPlaybackStatus.playing || VideoPlaybackStatus.buffering:
        unawaited(pause());
      case VideoPlaybackStatus.completed:
        unawaited(restart());
    }
  }

  /// Pauses playback and preserves the current status for later restoration.
  void hold() {
    if (_holdStatus != null) {
      return;
    }

    _holdStatus = state.status;
    unawaited(pause());
  }

  /// Restores playback to the status before [hold] was called.
  void release() {
    final status = _holdStatus;
    _holdStatus = null;

    switch (status) {
      case VideoPlaybackStatus.playing || VideoPlaybackStatus.buffering:
        unawaited(play());
      default:
    }
  }

  Future<void> restart() async {
    seekTo(Duration.zero);
    await play();
  }

  Future<void> setVolume(double volume) async {
    try {
      await _controller?.setVolume(volume);
    } catch (e) {
      _log.severe('Error setting volume: $e');
    }
  }

  Future<void> setLoop(bool loop) async {
    try {
      await _controller?.setLoop(loop);
    } catch (e) {
      _log.severe('Error setting loop: $e');
    }
  }

  void onNativePlaybackReady() {
    if (!mounted) {
      return;
    }

    final playbackInfo = _controller?.playbackInfo;
    final videoInfo = _controller?.videoInfo;

    if (playbackInfo == null || videoInfo == null) {
      return;
    }

    var status = _mapStatus(playbackInfo.status);
    if (playbackInfo.status == PlaybackStatus.stopped && state.status != VideoPlaybackStatus.completed) {
      // Never played yet, not completed = we show the resume button instead of the replay button
      status = VideoPlaybackStatus.paused;
    }

    if (status != VideoPlaybackStatus.playing) {
      // No playback = no loading indicator needed
      _bufferingTimer?.cancel();
    }

    _slowMotion = SlowMotion.of(framesPerSecond: _frameRate, duration: videoInfo.duration / 1000);
    _keepSpeed(playbackInfo.position);
    state = state.copyWith(position: _seen(playbackInfo.position), duration: _seen(videoInfo.duration), status: status);
  }

  void onNativePositionChanged() {
    if (!mounted || (_seekTimer?.isActive ?? false)) {
      return;
    }

    final playbackInfo = _controller?.playbackInfo;
    if (playbackInfo == null) {
      return;
    }

    _keepSpeed(playbackInfo.position);
    final position = _seen(playbackInfo.position);
    if (state.position == position) {
      return;
    }

    if (state.status == VideoPlaybackStatus.playing) {
      _startBufferingTimer();
    }

    state = state.copyWith(
      position: position,
      status: state.status == VideoPlaybackStatus.buffering ? VideoPlaybackStatus.playing : state.status,
    );
  }

  void onNativeStatusChanged() {
    if (!mounted || _isLoading || state.trouble != null) {
      return;
    }

    final playbackInfo = _controller?.playbackInfo;
    if (playbackInfo == null) {
      return;
    }

    final newStatus = _mapStatus(playbackInfo.status);
    switch (newStatus) {
      case VideoPlaybackStatus.playing:
        unawaited(WakelockPlus.enable());
        _startBufferingTimer();
      default:
        onNativePlaybackEnded();
    }

    if (state.status != newStatus) {
      state = state.copyWith(status: newStatus);
    }
  }

  void onNativePlaybackEnded() {
    unawaited(WakelockPlus.disable());
    _bufferingTimer?.cancel();
  }

  void _startBufferingTimer() {
    _bufferingTimer?.cancel();
    _bufferingTimer = Timer(const Duration(seconds: 1), () {
      if (mounted && state.status != VideoPlaybackStatus.completed && state.trouble == null) {
        state = state.copyWith(status: VideoPlaybackStatus.buffering);
      }
    });
  }

  static VideoPlaybackStatus _mapStatus(PlaybackStatus status) => switch (status) {
    PlaybackStatus.playing => VideoPlaybackStatus.playing,
    PlaybackStatus.paused => VideoPlaybackStatus.paused,
    PlaybackStatus.stopped => VideoPlaybackStatus.completed,
  };
}
