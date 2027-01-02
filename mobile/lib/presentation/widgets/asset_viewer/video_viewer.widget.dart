import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/phone_details.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/motion_playback.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/video_player_provider.dart';
import 'package:immich_mobile/providers/asset_viewer/viewer_sound.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:logging/logging.dart';
import 'package:native_video_player/native_video_player.dart';

enum VideoSound {
  /// As the person chose in the viewer ([viewerMutedProvider])
  viewer,

  /// Always
  on,

  /// Never
  off,
}

class NativeVideoViewer extends ConsumerStatefulWidget {
  final BaseAsset asset;
  final String? localFilePath;
  final bool isCurrent;
  final Widget image;

  /// Overrides the user's configured loop video setting, and that a motion photo plays once
  final bool? loopOverride;
  final VideoSound sound;

  const NativeVideoViewer({
    super.key,
    required this.asset,
    this.localFilePath,
    required this.image,
    this.isCurrent = false,
    this.loopOverride,
    this.sound = VideoSound.off,
  });

  @override
  ConsumerState<NativeVideoViewer> createState() => NativeVideoViewerState();
}

class NativeVideoViewerState extends ConsumerState<NativeVideoViewer> with WidgetsBindingObserver {
  static final _log = Logger('NativeVideoViewer');

  NativeVideoPlayerController? _controller;
  @visibleForTesting
  late final Future<VideoSource?> videoSource;
  Timer? _loadTimer;
  Timer? _connectionTimer;
  Timer? _pictureTimer;
  Timer? _readyTimer;
  bool _isVideoReady = false;
  bool _shouldPlayOnForeground = true;
  VideoSource? _source;

  /// The whole original, when the stream could not be played
  File? _download;
  Completer<void>? _downloading;

  /// Where it stopped, and that it was playing, to go on from there
  Duration _stoppedAt = Duration.zero;
  bool _wasPlaying = false;
  bool _askedForPicture = false;

  static const _noError = '';

  late final AssetMediaRepository _media = ref.read(assetMediaRepositoryProvider);

  bool get _isMuted => switch (widget.sound) {
    VideoSound.viewer => ref.read(viewerMutedProvider),
    VideoSound.on => false,
    VideoSound.off => true,
  };

  ViewerSound? _sound;

  /// Other apps' music only stops for a video that is heard.
  void _tellSound({bool isPlaying = false}) {
    if (widget.sound == VideoSound.viewer && widget.isCurrent) {
      _sound?.setAudible(isPlaying && !_isMuted, pause: () => mounted ? _notifier.pause() : null);
    }
  }

  VideoPlayerNotifier get _notifier => ref.read(videoPlayerProvider(widget.asset.id).notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    videoSource = _createSource();
    if (widget.sound == VideoSound.viewer) {
      _sound = ref.read(viewerMutedProvider.notifier);
    }
  }

  @override
  void didUpdateWidget(NativeVideoViewer oldWidget) {
    super.didUpdateWidget(oldWidget);

    // a finger on a motion photo that moves by itself: from then on it loops, with sound
    if (_controller != null && (widget.sound != oldWidget.sound || widget.loopOverride != oldWidget.loopOverride)) {
      unawaited(_applySoundAndLoop());
    }

    if (widget.isCurrent == oldWidget.isCurrent || _controller == null) {
      return;
    }

    if (!widget.isCurrent) {
      _loadTimer?.cancel();
      _connectionTimer?.cancel();
      _readyTimer?.cancel();
      _stopDownload();
      _sound?.setAudible(false);
      unawaited(_notifier.pause());
      return;
    }

    // Prevent unnecessary loading when swiping between assets.
    _loadTimer = Timer(const Duration(milliseconds: 200), _source != null && !_isVideoReady ? _again : _loadVideo);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loadTimer?.cancel();
    _connectionTimer?.cancel();
    _pictureTimer?.cancel();
    _readyTimer?.cancel();
    _stopDownload();
    if (_download case final file?) {
      unawaited(_media.discard(file));
    }
    _removeListeners();
    if (widget.isCurrent && (_sound?.mounted ?? false)) {
      _sound?.setAudible(false);
    }
    super.dispose();
  }

  @override
  Future<void> didChangeAppLifecycleState(AppLifecycleState state) async {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_shouldPlayOnForeground && _isVideoReady) {
          await _notifier.play();
        }
      case AppLifecycleState.paused:
        _shouldPlayOnForeground = await _controller?.isPlaying() ?? true;
        if (_shouldPlayOnForeground && mounted) {
          await _notifier.pause();
        }
      default:
    }
  }

  Future<VideoSource?> _createSource() async {
    if (!mounted) {
      return null;
    }

    final videoAsset = await ref.read(assetServiceProvider).getAsset(widget.asset) ?? widget.asset;
    if (!mounted) {
      return null;
    }

    try {
      final storageRepository = ref.read(storageRepositoryProvider);
      final localFilePath = widget.localFilePath;
      if (localFilePath != null) {
        final file = File(localFilePath);
        // ignore: avoid_slow_async_io
        if (!await file.exists()) {
          throw Exception('No file found for the video');
        }

        return await VideoSource.init(
          path: CurrentPlatform.isAndroid ? file.uri.toString() : file.path,
          type: VideoSourceType.file,
        );
      }

      // Attempt to retrieve LocalAsset, falling back to remote if it cannot be found
      final localAsset = await _localPlaybackAsset(videoAsset);

      if (localAsset != null) {
        final file = localAsset.isMotionPhoto
            ? await storageRepository.getMotionFileForAsset(localAsset)
            : await storageRepository.getFileForAsset(localAsset.id);

        if (!mounted) {
          return null;
        }

        // Pass a file:// URI so Android's Uri.parse doesn't
        // interpret characters like '#' as fragment identifiers.
        if (file != null) {
          return await VideoSource.init(
            path: CurrentPlatform.isAndroid ? file.uri.toString() : file.path,
            type: VideoSourceType.file,
          );
        }

        if (videoAsset is! RemoteAsset) {
          throw Exception('No file found for the video');
        }
        _log.warning('Local file missing for ${videoAsset.localId}, playing the remote copy');
      }

      final remoteAsset = videoAsset as RemoteAsset;

      final serverEndpoint = Store.get(StoreKey.serverEndpoint);
      if (!context.mounted) {
        return null;
      }

      // (the original of a motion photo of Android is the photo: its video is what playback answers with)
      final isOriginalVideo = ref.read(appConfigProvider).viewer.loadOriginalVideo && !remoteAsset.hasEmbeddedMotion;
      final String postfixUrl = isOriginalVideo ? 'original' : 'video/playback';
      final String assetId = remoteAsset.livePhotoVideoId ?? remoteAsset.id;
      final String videoUrl = '$serverEndpoint/assets/$assetId/$postfixUrl';

      return await VideoSource.init(
        path: videoUrl,
        type: VideoSourceType.network,
        headers: ApiService.getRequestHeaders(),
      );
    } catch (error) {
      _log.severe('Error creating video source for ${videoAsset.heroTag}: $error');
      return null;
    }
  }

  Future<LocalAsset?> _localPlaybackAsset(BaseAsset baseAsset) async {
    if (!baseAsset.hasLocal) {
      return null;
    }

    LocalAsset? localAsset;

    if (baseAsset is LocalAsset) {
      localAsset = baseAsset;
    } else {
      final localId = (baseAsset as RemoteAsset).localId;
      localAsset = localId != null ? await ref.read(assetServiceProvider).getLocalAsset(localId) : null;
    }

    if (localAsset == null) {
      _log.severe(
        'Invariant violation: asset ${baseAsset.localId} is marked `hasLocal` but local asset could not be retrieved',
      );

      return null;
    }

    // Clients (local) may not correctly recognize a given asset as a motion photo. This allows for a scenario where both remote and local
    // have the same asset (hash), but only the remote properly recognizes it as a motion asset
    // If this scenario occurs, fall back to using the remote asset
    if (baseAsset.isMotionPhoto && !localAsset.isMotionPhoto) {
      // Platform mismatch for motion photo, use remote instead
      _log.warning(
        'Mismatched local and remote motion states on ${baseAsset.localId}, local = ${localAsset.isMotionPhoto}, remote = ${baseAsset.isMotionPhoto}',
      );

      return null;
    }

    return localAsset;
  }

  Future<void> _onPlaybackReady() async {
    if (!mounted || !widget.isCurrent) {
      return;
    }

    _readyTimer?.cancel();
    if (_hasNoPicture()) {
      return;
    }
    _notifier.onNativePlaybackReady();

    // onPlaybackReady may be called multiple times, usually when more data
    // loads. If this is not the first time that the player has become ready, we
    // should not autoplay.
    if (_isVideoReady) {
      return;
    }

    setState(() => _isVideoReady = true);

    if (_stoppedAt > Duration.zero) {
      _notifier.seekTo(_stoppedAt);
      _stoppedAt = Duration.zero;
    }

    if (ref.read(assetViewerProvider).showingDetails) {
      return;
    }

    final autoPlayVideo = ref.read(appConfigProvider).viewer.autoPlayVideo;
    if (autoPlayVideo || _wasPlaying || widget.asset.isMotionPhoto) {
      await _notifier.play();
    }
  }

  Future<void> _findFrameRate(VideoSource source, VideoPlayerNotifier notifier) async {
    try {
      final id = widget.asset.remoteId;
      notifier.setFrameRate(
        source.type == VideoSourceType.file
            ? await PhoneDetails.frameRate(File.fromUri(Uri.parse(source.path)))
            : id == null || !DrimeService.isRunning
            ? null
            : await DrimeService.instance.frameRate(id),
      );
    } catch (error) {
      _log.info('Pictures a second are not known: $error');
    }
  }

  void _onPlaybackEnded() {
    if (!mounted) {
      return;
    }

    _notifier.onNativePlaybackEnded();

    if (_controller?.playbackInfo?.status == PlaybackStatus.stopped) {
      ref.read(motionPlaybackProvider.notifier).state = null;
    }
  }

  void _onPlaybackPositionChanged() {
    if (!mounted) {
      return;
    }
    _notifier.onNativePositionChanged();
  }

  void _onPlaybackStatusChanged() {
    if (!mounted) {
      return;
    }
    _notifier.onNativeStatusChanged();
    _tellSound(isPlaying: _controller?.playbackInfo?.status == PlaybackStatus.playing);
  }

  /// Android plays the sound of a video whose picture it can't show, and reports no error. true: that is such a video.
  bool _hasNoPicture() {
    final nc = _controller;
    if (nc == null || (nc.videoInfo?.height ?? 1) > 0) {
      return false;
    }
    if (!_askedForPicture) {
      _askedForPicture = true;
      // The size may only be known a moment later. The player tells it when it is ready again, after a jump.
      _pictureTimer = Timer(
        const Duration(milliseconds: 1500),
        () => nc.seekTo(nc.onPlaybackPositionChanged.value + 1),
      );
      return false;
    }
    _log.warning('The picture of the video ${widget.asset.id} can not be shown');
    unawaited(nc.pause());
    _giveUp(VideoTrouble.format);
    return true;
  }

  void _onError() {
    if (!mounted || _controller?.onError.value == _noError) {
      return;
    }
    _log.warning('The player failed for ${widget.asset.id}: ${_controller?.onError.value}');
    unawaited(_afterError());
  }

  Future<void> _afterError() async {
    _readyTimer?.cancel();
    final notifier = _notifier;
    final state = ref.read(videoPlayerProvider(widget.asset.id));
    _wasPlaying = state.status == VideoPlaybackStatus.playing || state.status == VideoPlaybackStatus.buffering;
    _stoppedAt = state.position;
    _isVideoReady = false;

    if (_source?.type != VideoSourceType.network) {
      _giveUp(VideoTrouble.format);
      return;
    }
    if (await _isOffline()) {
      _giveUp(VideoTrouble.needsConnection);
      return;
    }
    if (!mounted || !widget.isCurrent) {
      return;
    }

    // Once more from the whole file
    notifier.onWaiting();
    final asset = widget.asset;
    final id = asset is RemoteAsset ? asset.livePhotoVideoId ?? asset.id : asset.remoteId;
    final cancel = _downloading = Completer<void>();
    final file = id == null ? null : await _media.downloadOriginal(id, name: asset.name, cancel: cancel);
    if (!mounted || cancel.isCompleted) {
      if (file != null) {
        unawaited(_media.discard(file));
      }
      return;
    }
    _downloading = null;
    if (file == null) {
      _giveUp(await _isOffline() ? VideoTrouble.needsConnection : VideoTrouble.notLoaded);
      return;
    }
    _download = file;
    await _play(await VideoSource.init(path: file.uri.toString(), type: VideoSourceType.file));
  }

  void _stopDownload() {
    if (_downloading case final download? when !download.isCompleted) {
      download.complete();
    }
    _downloading = null;
  }

  Future<bool> _isOffline() async {
    try {
      return (await ref.read(connectivityApiProvider).getCapabilities()).isEmpty;
    } catch (_) {
      return false;
    }
  }

  void _giveUp(VideoTrouble trouble) {
    if (!mounted) {
      return;
    }
    if (widget.asset.isMotionPhoto) {
      // The photo itself is there, that is enough.
      _notifier.onTrouble(null);
      ref.read(motionPlaybackProvider.notifier).state = null;
      return;
    }
    setState(() => _isVideoReady = false);
    _notifier.onTrouble(trouble);
    _connectionTimer?.cancel();
    if (trouble == VideoTrouble.needsConnection) {
      _connectionTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (!await _isOffline() && mounted && widget.isCurrent && _connectionTimer?.isActive == true) {
          await _again();
        }
      });
    }
  }

  Future<void> _again() async {
    _connectionTimer?.cancel();
    if (_downloading != null || _controller == null) {
      return;
    }
    final file = _download;
    final source = file != null && file.existsSync()
        ? await VideoSource.init(path: file.uri.toString(), type: VideoSourceType.file)
        : await _createSource();
    if (mounted && widget.isCurrent) {
      await _play(source);
    }
  }

  void _removeListeners() {
    _controller?.onError.removeListener(_onError);
    _controller?.onPlaybackPositionChanged.removeListener(_onPlaybackPositionChanged);
    _controller?.onPlaybackStatusChanged.removeListener(_onPlaybackStatusChanged);
    _controller?.onPlaybackReady.removeListener(_onPlaybackReady);
    _controller?.onPlaybackEnded.removeListener(_onPlaybackEnded);
  }

  Future<void> _loadVideo() async {
    final nc = _controller;
    if (nc == null || nc.videoSource != null || !mounted) {
      return;
    }

    await _play(await videoSource);
  }

  Future<void> _play(VideoSource? source) async {
    final nc = _controller;
    if (nc == null || !mounted) {
      return;
    }
    _source = source;
    if (source == null) {
      _giveUp(VideoTrouble.notLoaded);
      return;
    }
    if (source.type == VideoSourceType.network && await _isOffline()) {
      _giveUp(VideoTrouble.needsConnection);
      return;
    }
    if (!mounted) {
      return;
    }
    // (the same error twice would not be told)
    nc.onError.value = _noError;
    _askedForPicture = false;
    // (errors without a text never arrive here)
    _readyTimer?.cancel();
    _readyTimer = Timer(Duration(seconds: source.type == VideoSourceType.network ? 45 : 15), () {
      if (mounted && !_isVideoReady) {
        _log.warning('The player says nothing for ${widget.asset.id}');
        unawaited(_afterError());
      }
    });

    // Grab refs to prevent reading after dispose
    final loopVideo = _isLooping;
    final localNotifier = _notifier;

    if (!widget.asset.isMotionPhoto) {
      unawaited(_findFrameRate(source, localNotifier));
    }
    await localNotifier.load(source);
    await localNotifier.setLoop(loopVideo);
    await localNotifier.setVolume(_isMuted ? 0 : 1);
  }

  bool get _isLooping =>
      widget.loopOverride ?? (!widget.asset.isMotionPhoto && ref.read(appConfigProvider).viewer.loopVideo);

  Future<void> _applySoundAndLoop() async {
    final notifier = _notifier;
    final isMuted = _isMuted;
    await notifier.setLoop(_isLooping);
    await notifier.setVolume(isMuted ? 0 : 1);
  }

  @visibleForTesting
  void attach(NativeVideoPlayerController nc) {
    if (_controller != null || !mounted) {
      return;
    }

    _notifier.attachController(nc);

    nc.onPlaybackPositionChanged.addListener(_onPlaybackPositionChanged);
    nc.onPlaybackStatusChanged.addListener(_onPlaybackStatusChanged);
    nc.onPlaybackReady.addListener(_onPlaybackReady);
    nc.onPlaybackEnded.addListener(_onPlaybackEnded);
    nc.onError.addListener(_onError);

    _controller = nc;

    if (widget.isCurrent) {
      unawaited(_loadVideo());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.sound == VideoSound.viewer) {
      ref.listen(viewerMutedProvider, (_, isMuted) {
        if (widget.isCurrent) {
          unawaited(_notifier.setVolume(isMuted ? 0 : 1));
          _tellSound(isPlaying: _controller?.playbackInfo?.status == PlaybackStatus.playing);
        }
      });
    }
    final (status, trouble) = ref.watch(videoPlayerProvider(widget.asset.id).select((v) => (v.status, v.trouble)));
    // https://github.com/flutter/flutter/issues/97499: iOS platform views are only disposed in frames containing platform views, or on
    // the first frame after a platform view disappears. Animating this view away uses those disappearing frames. Instead, forcibly remove
    // the view from the tree when we start a route transition, which has the side effect of properly ordering the `dispose`
    final showPlayer = ModalRoute.of(context)?.isActive ?? true;

    final player = IgnorePointer(
      child: Stack(
        children: [
          if (!_isVideoReady || widget.asset.isMotionPhoto || !showPlayer) Positioned.fill(child: widget.image),
          if (showPlayer) ...[
            Visibility.maintain(
              visible: _isVideoReady,
              child: NativeVideoPlayerView(onViewReady: attach),
            ),
            Center(
              child: AnimatedOpacity(
                opacity: status == VideoPlaybackStatus.buffering ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 400),
                child: const CircularProgressIndicator(),
              ),
            ),
          ],
        ],
      ),
    );
    if (trouble == null || !showPlayer) {
      return player;
    }
    return Stack(
      children: [
        Positioned.fill(child: player),
        Center(
          child: VideoTroubleNote(
            trouble: trouble,
            isSafe: widget.asset.hasRemote,
            onRetry: trouble == VideoTrouble.notLoaded ? _again : null,
          ),
        ),
      ],
    );
  }
}

/// Says why a video does not play, instead of a wheel that turns forever.
class VideoTroubleNote extends StatelessWidget {
  final VideoTrouble trouble;

  /// The original is in Drime.
  final bool isSafe;
  final VoidCallback? onRetry;

  const VideoTroubleNote({super.key, required this.trouble, required this.isSafe, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final (icon, title, text) = switch (trouble) {
      VideoTrouble.needsConnection => (Icons.cloud_off_rounded, context.t.video_needs_connection, null),
      VideoTrouble.format => (
        Icons.videocam_off_outlined,
        context.t.video_format,
        isSafe ? context.t.video_format_safe : context.t.video_format_phone,
      ),
      VideoTrouble.notLoaded => (
        Icons.videocam_off_outlined,
        context.t.video_not_loaded,
        isSafe ? context.t.video_not_loaded_safe : null,
      ),
    };
    return Container(
      margin: const EdgeInsets.all(20),
      padding: const EdgeInsets.all(24),
      constraints: const BoxConstraints(maxWidth: 420),
      decoration: const BoxDecoration(color: Color(0x99000000), borderRadius: BorderRadius.all(Radius.circular(24))),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          Icon(icon, size: 40, color: Colors.white),
          Text(
            title,
            textAlign: TextAlign.center,
            style: context.textTheme.titleMedium?.copyWith(color: Colors.white),
          ),
          if (text != null)
            Text(
              text,
              textAlign: TextAlign.center,
              style: context.textTheme.bodyMedium?.copyWith(color: Colors.white70),
            ),
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: Text(context.t.retry),
            ),
        ],
      ),
    );
  }
}
