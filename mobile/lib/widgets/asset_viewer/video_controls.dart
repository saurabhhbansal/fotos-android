import 'package:async/async.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/duration_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/scrub_bar.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/video_player_provider.dart';
import 'package:immich_mobile/providers/asset_viewer/viewer_sound.provider.dart';
import 'package:immich_mobile/widgets/asset_viewer/animated_play_pause.dart';

class VideoControls extends ConsumerStatefulWidget {
  final String videoPlayerName;

  static const List<Shadow> _controlShadows = [Shadow(color: Colors.black87, blurRadius: 6, offset: Offset(0, 1))];

  const VideoControls({super.key, required this.videoPlayerName});

  @override
  ConsumerState<VideoControls> createState() => _VideoControlsState();
}

class _VideoControlsState extends ConsumerState<VideoControls> {
  late final RestartableTimer _hideTimer;

  /// A finger is on the time bar: how fine it moves
  double? _scrubSpeed;

  AutoDisposeStateNotifierProvider<VideoPlayerNotifier, VideoPlayerState> get _provider =>
      videoPlayerProvider(widget.videoPlayerName);

  @override
  void initState() {
    super.initState();
    _hideTimer = RestartableTimer(const Duration(seconds: 5), _onHideTimer);
  }

  @override
  void didUpdateWidget(covariant VideoControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoPlayerName != widget.videoPlayerName) {
      _hideTimer.reset();
    }
  }

  @override
  void dispose() {
    _hideTimer.cancel();
    super.dispose();
  }

  void _onHideTimer() {
    if (!mounted) {
      return;
    }
    if (ref.read(_provider).status == VideoPlaybackStatus.playing) {
      ref.read(assetViewerProvider.notifier).setControls(false);
    }
  }

  void _toggle() => ref.read(_provider.notifier).toggle();

  void _onScrub(double? speed) {
    if (_scrubSpeed == speed) {
      return;
    }
    final notifier = ref.read(_provider.notifier);
    if (_scrubSpeed == null) {
      notifier.hold();
    }
    if (speed == null) {
      notifier.release();
    }
    setState(() => _scrubSpeed = speed);
    _hideTimer.reset();
  }

  @override
  Widget build(BuildContext context) {
    final (position, duration) = ref.watch(_provider.select((v) => (v.position, v.duration)));

    final videoStatus = ref.watch(_provider.select((v) => v.status));
    final isPlaying = videoStatus == VideoPlaybackStatus.playing || videoStatus == VideoPlaybackStatus.buffering;
    final isFinished = videoStatus == VideoPlaybackStatus.completed;

    ref.listen(assetViewerProvider.select((v) => v.showingControls), (prev, showing) {
      if (showing && prev != showing) {
        _hideTimer.reset();
      }
    });
    ref.listen(_provider.select((v) => v.status), (_, _) => _hideTimer.reset());

    final notifier = ref.watch(_provider.notifier);
    final isMuted = ref.watch(viewerMutedProvider);
    final isLoaded = duration != Duration.zero;
    final speed = _scrubSpeed;

    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 16, bottom: 12),
      child: Column(
        spacing: 4,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: isFinished ? context.t.replay : (isPlaying ? context.t.pause : context.t.play),
                iconSize: 32,
                padding: const EdgeInsets.all(12),
                constraints: const BoxConstraints(),
                icon: isFinished
                    ? const Icon(Icons.replay, color: Colors.white, shadows: VideoControls._controlShadows)
                    : AnimatedPlayPause(
                        color: Colors.white,
                        playing: isPlaying,
                        shadows: VideoControls._controlShadows,
                      ),
                onPressed: _toggle,
              ),
              const Spacer(),
              if (speed != null && speed < 1)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Text(switch (speed) {
                    0.5 => '½×',
                    0.25 => '¼×',
                    _ => '$speed×',
                  }, style: const TextStyle(color: Colors.white, shadows: VideoControls._controlShadows)),
                ),
              IgnorePointer(
                child: Text(
                  // to the hundredth while an exact moment is looked for
                  "${speed == null ? position.format() : position.formatExact()} / ${duration.format()}",
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                    fontFeatures: [FontFeature.tabularFigures()],
                    shadows: VideoControls._controlShadows,
                  ),
                ),
              ),
              IconButton(
                tooltip: isMuted ? context.t.video_sound_on : context.t.video_sound_off,
                icon: Icon(
                  isMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                  color: Colors.white,
                  shadows: VideoControls._controlShadows,
                ),
                onPressed: () {
                  _hideTimer.reset();
                  ref.read(viewerMutedProvider.notifier).toggle();
                },
              ),
            ],
          ),
          ScrubBar(
            value: isLoaded ? position.inMicroseconds / duration.inMicroseconds : 0,
            onChanged: isLoaded ? (to) => notifier.seekTo(duration * to) : null,
            onScrub: _onScrub,
          ),
        ],
      ),
    );
  }
}
