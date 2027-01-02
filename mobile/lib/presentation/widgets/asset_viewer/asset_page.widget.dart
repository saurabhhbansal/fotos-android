import 'dart:async';
import 'dart:math' as math;

import 'package:auto_route/auto_route.dart';
import 'package:flutter/gestures.dart' show Drag, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/events.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/domain/utils/event_stream.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/scroll_extensions.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_details.widget.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_stack.provider.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_stack.widget.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/ocr_overlay.widget.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/video_viewer.widget.dart';
import 'package:immich_mobile/presentation/widgets/images/image_provider.dart';
import 'package:immich_mobile/presentation/widgets/images/progressive_image.widget.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/motion_playback.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/network.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_file_path.provider.dart';
import 'package:immich_mobile/widgets/common/immich_loading_indicator.dart';
import 'package:immich_mobile/widgets/photo_view/photo_view.dart';

enum _DragIntent { none, scroll, dismiss }

class AssetPage extends ConsumerStatefulWidget {
  final int index;
  final int heroOffset;
  final void Function(int direction)? onTapNavigate;

  const AssetPage({super.key, required this.index, required this.heroOffset, this.onTapNavigate});

  @override
  ConsumerState createState() => _AssetPageState();
}

class _AssetPageState extends ConsumerState<AssetPage> {
  /// A photo that is only swiped past does not move, and its motion is not loaded
  static const _beforeGlance = Duration(milliseconds: 500);

  Timer? _glanceTimer;

  /// The photo that has moved by itself, or is about to, since it came to the screen
  String? _glanced;

  /// Counts the returns of the network
  int _reconnects = 0;

  PhotoViewControllerBase? _viewController;
  StreamSubscription? _scaleBoundarySub;
  StreamSubscription? _eventSubscription;

  AssetViewerStateNotifier get _viewer => ref.read(assetViewerProvider.notifier);

  late PhotoViewControllerValue _initialPhotoViewState;

  bool _showingDetails = false;
  bool _isZoomed = false;
  bool _isHeld = false;
  bool _restoreControlsAfterZoom = false;
  // Frozen during dismiss drag + settle to prevent widget tree swap mid-animation.
  bool _wasMotionPlayingAtDismiss = false;
  bool _isDismissAnimating = false;

  final _scrollController = SnapScrollController();
  double _snapOffset = 0.0;
  static const double _maxImagePixelSize = 12.0;

  DragStartDetails? _dragStart;
  _DragIntent _dragIntent = _DragIntent.none;
  Drag? _drag;

  BaseAsset? _asset;

  @override
  void initState() {
    super.initState();
    _eventSubscription = EventStream.shared.listen(_onEvent);
    _asset = ref.read(timelineServiceProvider).getAssetSafe(widget.index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      _scrollController.snapPosition.snapOffset = _snapOffset;
      if (_showingDetails && _snapOffset > 0) {
        _scrollController.jumpTo(_snapOffset);
      }
    });
  }

  @override
  void didUpdateWidget(AssetPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      _asset = ref.read(timelineServiceProvider).getAssetSafe(widget.index);
    }
  }

  @override
  void dispose() {
    _glanceTimer?.cancel();
    _scrollController.dispose();
    unawaited(_scaleBoundarySub?.cancel());
    unawaited(_eventSubscription?.cancel());
    super.dispose();
  }

  void _onEvent(Event event) {
    switch (event) {
      case ViewerShowDetailsEvent():
        _showDetails();
      case TimelineReloadEvent():
        final asset = ref.read(timelineServiceProvider).getAssetSafe(widget.index);
        if (asset != _asset) {
          _isZoomed = false;
          _viewer.setZoomed(false);
          setState(() => _asset = asset);
        }
      default:
    }
  }

  void _showDetails() {
    if (!_scrollController.hasClients || _snapOffset <= 0) {
      return;
    }
    _viewer.setShowingDetails(true);
    unawaited(_scrollController.animateTo(_snapOffset, duration: Durations.medium2, curve: Curves.easeOutCubic));
  }

  bool _willClose(double scrollVelocity) =>
      _scrollController.hasClients &&
      _snapOffset > 0 &&
      _scrollController.position.pixels < _snapOffset &&
      SnapScrollPhysics.target(_scrollController.position, scrollVelocity, _snapOffset) <
          SnapScrollPhysics.minSnapDistance;

  void _syncShowingDetails() {
    final offset = _scrollController.offset;
    if (offset > SnapScrollPhysics.minSnapDistance) {
      _viewer.setShowingDetails(true);
    } else if (offset < SnapScrollPhysics.minSnapDistance - kTouchSlop) {
      _viewer.setShowingDetails(false);
    }
  }

  void _beginDrag(DragStartDetails details) {
    _dragStart = details;

    if (_viewController != null) {
      _initialPhotoViewState = _viewController!.value;
    }

    if (_showingDetails) {
      _dragIntent = _DragIntent.scroll;
      _startProxyDrag();
    }
  }

  void _startProxyDrag() {
    if (_scrollController.hasClients && _dragStart != null) {
      _drag = _scrollController.position.drag(_dragStart!, () => _drag = null);
    }
  }

  void _updateDrag(DragUpdateDetails details) {
    if (_dragStart == null) {
      return;
    }

    if (_dragIntent == _DragIntent.none) {
      _dragIntent = switch ((details.globalPosition - _dragStart!.globalPosition).dy) {
        < 0 => _DragIntent.scroll,
        > 0 => _DragIntent.dismiss,
        _ => _DragIntent.none,
      };
      if (_dragIntent == _DragIntent.dismiss) {
        _wasMotionPlayingAtDismiss = ref.read(motionPlaybackProvider) != null;
      }
    }

    switch (_dragIntent) {
      case _DragIntent.none:
      case _DragIntent.scroll:
        if (_drag == null) {
          _startProxyDrag();
        }
        _drag?.update(details);

        _syncShowingDetails();
      case _DragIntent.dismiss:
        _handleDragDown(context, details.localPosition - _dragStart!.localPosition);
    }
  }

  void _endDrag(DragEndDetails details) {
    if (_dragStart == null) {
      return;
    }

    final start = _dragStart;
    _dragStart = null;

    final intent = _dragIntent;
    _dragIntent = _DragIntent.none;

    switch (intent) {
      case _DragIntent.none:
      case _DragIntent.scroll:
        final scrollVelocity = -(details.primaryVelocity ?? 0.0);
        _viewer.setShowingDetails(!_willClose(scrollVelocity));

        _drag?.end(details);
        _drag = null;
      case _DragIntent.dismiss:
        const popThreshold = 75.0;
        if (details.localPosition.dy - start!.localPosition.dy > popThreshold) {
          unawaited(context.maybePop());
          return;
        }
        _viewer.setOpacity(1.0);
        _isDismissAnimating = true;
        unawaited(
          _viewController
              ?.animateMultiple(
                position: _initialPhotoViewState.position,
                scale: _viewController?.initialScale ?? _initialPhotoViewState.scale,
                rotation: _initialPhotoViewState.rotation,
              )
              .whenComplete(() {
                if (!mounted) {
                  return;
                }
                setState(() => _isDismissAnimating = false);
              }),
        );
    }
  }

  void _onDragStart(
    BuildContext context,
    DragStartDetails details,
    PhotoViewControllerBase controller,
    PhotoViewScaleStateController scaleStateController,
  ) {
    if (!_showingDetails && _isZoomed) {
      return;
    }
    _beginDrag(details);
  }

  void _onDragUpdate(BuildContext context, DragUpdateDetails details, PhotoViewControllerValue _) =>
      _updateDrag(details);

  void _onDragEnd(BuildContext context, DragEndDetails details, PhotoViewControllerValue _) => _endDrag(details);

  void _onDragCancel() => _endDrag(DragEndDetails(primaryVelocity: 0.0));

  void _handleDragDown(BuildContext context, Offset delta) {
    const dragRatio = 0.2;

    final distance = delta.dy.abs();
    final maxScaleDistance = context.height * 0.5;
    final scaleReduction = (distance / maxScaleDistance).clamp(0.0, dragRatio);
    final initialScale = _viewController?.initialScale ?? _initialPhotoViewState.scale;
    final updatedScale = initialScale != null ? initialScale * (1.0 - scaleReduction) : null;

    final opacity = 1.0 - (scaleReduction / dragRatio);

    _viewController?.updateMultiple(position: _initialPhotoViewState.position + delta, scale: updatedScale);
    _viewer.setOpacity(opacity);
  }

  void _onTapUp(BuildContext context, TapUpDetails details, PhotoViewControllerValue controllerValue) {
    if (_showingDetails || _dragStart != null) {
      return;
    }

    _restoreControlsAfterZoom = false;

    final tapToNavigate = ref.read(appConfigProvider).viewer.tapToNavigate;
    if (!tapToNavigate) {
      _viewer.toggleControls();
      return;
    }

    final tapX = details.globalPosition.dx;
    final screenWidth = context.width;

    // Navigate if the user taps in the leftmost or rightmost quarter of the screen
    final tappedLeftSide = tapX < screenWidth / 4;
    final tappedRightSide = tapX > screenWidth * (3 / 4);

    if (tappedLeftSide) {
      widget.onTapNavigate?.call(-1);
    } else if (tappedRightSide) {
      widget.onTapNavigate?.call(1);
    } else {
      _viewer.toggleControls();
    }
  }

  /// A motion photo moves once when it comes to rest, if videos play by themselves
  void _glanceAt(BaseAsset asset, {required bool isCurrent}) {
    final photo = isCurrent && asset.isMotionPhoto ? asset.heroTag : null;
    if (photo == _glanced) {
      return;
    }
    _glanced = photo;
    _glanceTimer?.cancel();
    if (photo == null || !ref.read(appConfigProvider).viewer.autoPlayVideo) {
      return;
    }
    _glanceTimer = Timer(_beforeGlance, () {
      final isBusy = _isZoomed || _showingDetails || _dragStart != null;
      if (mounted && !isBusy && ref.read(motionPlaybackProvider) == null) {
        ref.read(motionPlaybackProvider.notifier).state = MotionPlayback.glance;
      }
    });
  }

  void _onLongPress(BuildContext context, LongPressStartDetails details, PhotoViewControllerValue controllerValue) {
    _isHeld = true;
    ref.read(motionPlaybackProvider.notifier).state = MotionPlayback.held;
  }

  /// The motion of a held photo ends with the finger. (The photo's own gestures don't notice that: the player took its place.)
  void _onRelease(PointerEvent _) {
    if (!_isHeld) {
      return;
    }
    _isHeld = false;
    ref.read(motionPlaybackProvider.notifier).state = null;
  }

  void _onScaleStateChanged(PhotoViewScaleState scaleState) {
    _isZoomed = scaleState == PhotoViewScaleState.zoomedIn || scaleState == PhotoViewScaleState.covering;
    _viewer.setZoomed(_isZoomed);

    if (scaleState != PhotoViewScaleState.initial) {
      if (_dragStart == null) {
        _restoreControlsAfterZoom |= ref.read(assetViewerProvider).showingControls;
        _viewer.setControls(false);
      }
      return;
    }

    if (!_showingDetails && _restoreControlsAfterZoom) {
      _viewer.setControls(true);
    }

    _restoreControlsAfterZoom = false;
  }

  void _listenForScaleBoundaries(PhotoViewControllerBase? controller) {
    unawaited(_scaleBoundarySub?.cancel());
    _scaleBoundarySub = null;
    if (controller == null || controller.scaleBoundaries != null) {
      return;
    }
    _scaleBoundarySub = controller.outputStateStream.listen((_) {
      if (controller.scaleBoundaries != null) {
        unawaited(_scaleBoundarySub?.cancel());
        _scaleBoundarySub = null;
        if (mounted) {
          setState(() {});
        }
      }
    });
  }

  double _getImageHeight(double maxWidth, double maxHeight, BaseAsset? asset) {
    final sb = _viewController?.scaleBoundaries;
    if (sb != null) {
      return sb.childSize.height * sb.initialScale;
    }

    if (asset == null || asset.width == null || asset.height == null) {
      return maxHeight;
    }

    final r = asset.width! / asset.height!;
    return math.min(maxWidth / r, maxHeight);
  }

  void _onPageBuild(PhotoViewControllerBase controller) {
    _viewController = controller;
    _listenForScaleBoundaries(controller);
  }

  /// Forgets what came of the picture so far, and loads it anew
  Future<void> _loadAgain(BaseAsset asset, Size? remoteThumbnailSize) async {
    final size = context.sizeData;
    for (final isSharp in const [false, true]) {
      await getFullImageProvider(asset, size: size, remoteThumbnailSize: remoteThumbnailSize, isSharp: isSharp).evict();
    }
    if (mounted) {
      setState(() => _reconnects++);
    }
  }

  Widget _buildPhotoView({
    required BaseAsset asset,
    required PhotoViewHeroAttributes? heroAttributes,
    required bool isCurrent,
    required bool isPlayingMotionVideo,
    required MotionPlayback? motion,
    required String? localFilePath,
    required Size? remoteThumbnailSize,
    required bool isZoomed,
    required bool alwaysSharp,
  }) {
    final size = context.sizeData;
    ImageProvider picture({bool isSharp = false}) => getFullImageProvider(
      asset,
      size: size,
      localFilePath: localFilePath,
      remoteThumbnailSize: remoteThumbnailSize,
      isSharp: isSharp,
    );

    if (asset.isImage && !isPlayingMotionVideo) {
      return SharpWhenAtRest(
        isCurrent: isCurrent,
        isZoomed: isZoomed,
        // a photo that is only in Drime loads its original when somebody zooms in
        always: alwaysSharp && asset.hasLocal,
        builder: (isSharp) => ProgressiveImage(
          key: ValueKey(_reconnects),
          provider: picture(isSharp: isSharp),
          builder: (context, provider) => PhotoView(
            key: Key(asset.heroTag),
            index: widget.index,
            imageProvider: provider,
            heroAttributes: heroAttributes,
            loadingBuilder: (context, progress, index) => const Center(child: ImmichLoadingIndicator()),
            gaplessPlayback: true,
            filterQuality: FilterQuality.high,
            tightMode: true,
            enablePanAlways: true,
            maxScale: _maxImagePixelSize,
            disableScaleGestures: _showingDetails,
            scaleStateChangedCallback: _onScaleStateChanged,
            onPageBuild: _onPageBuild,
            onDragStart: _onDragStart,
            onDragUpdate: _onDragUpdate,
            onDragEnd: _onDragEnd,
            onDragCancel: _onDragCancel,
            onTapUp: _onTapUp,
            onLongPressStart: asset.isMotionPhoto ? _onLongPress : null,
            errorBuilder: (_, _, _) => SizedBox(
              width: size.width,
              height: size.height,
              child: Thumbnail.fromAsset(asset: asset, fit: BoxFit.contain),
            ),
          ),
        ),
      );
    }

    return PhotoView.customChild(
      key: Key(asset.heroTag),
      childSize: asset.width != null && asset.height != null
          ? Size(asset.width!.toDouble(), asset.height!.toDouble())
          : null,
      onDragStart: _onDragStart,
      onDragUpdate: _onDragUpdate,
      onDragEnd: _onDragEnd,
      onDragCancel: _onDragCancel,
      onTapUp: _onTapUp,
      onLongPressStart: asset.isMotionPhoto ? _onLongPress : null,
      scaleStateChangedCallback: _onScaleStateChanged,
      heroAttributes: heroAttributes,
      filterQuality: FilterQuality.high,
      basePosition: Alignment.center,
      disableScaleGestures: _showingDetails,
      minScale: PhotoViewComputedScale.contained,
      maxScale: _maxImagePixelSize,
      initialScale: PhotoViewComputedScale.contained,
      tightMode: true,
      onPageBuild: _onPageBuild,
      enablePanAlways: true,
      child: NativeVideoViewer(
        key: _NativeVideoViewerKey(asset.heroTag),
        asset: asset,
        localFilePath: localFilePath,
        isCurrent: isCurrent,
        sound: switch (motion) {
          _ when !asset.isMotionPhoto => VideoSound.viewer,
          MotionPlayback.glance => VideoSound.off,
          _ => VideoSound.on,
        },
        loopOverride: asset.isMotionPhoto ? motion == MotionPlayback.held : null,
        image: Image(image: picture(), fit: BoxFit.contain, alignment: Alignment.center),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final (currentAsset, thumbnailSize) = ref.watch(
      assetViewerProvider.select((s) => (s.currentAsset, s.thumbnailSize)),
    );
    _showingDetails = ref.watch(assetViewerProvider.select((s) => s.showingDetails));
    final stackIndex = ref.watch(assetViewerProvider.select((s) => s.stackIndex));
    final motion = ref.watch(motionPlaybackProvider);
    // Preserve the playback status while dismissing to prevent switching views mid-animation.
    final isPlayingMotionVideo = (_dragIntent == _DragIntent.dismiss || _isDismissAnimating)
        ? _wasMotionPlayingAtDismiss
        : motion != null;
    final timelineOrigin = ref.watch(timelineServiceProvider).origin;
    final isZoomed = ref.watch(assetViewerProvider.select((s) => s.isZoomed));
    final alwaysSharp = ref.watch(appConfigProvider.select((config) => config.image.loadOriginal));
    final showingOcr = ref.watch(assetViewerProvider.select((s) => s.showingOcr));

    final asset = _asset;
    if (asset == null) {
      return const Center(child: ImmichLoadingIndicator());
    }

    BaseAsset displayAsset = asset;
    final showAssetStack = ref.watch(timelineServiceProvider.select((s) => s.origin != TimelineOrigin.trash));
    final stackChildren = showAssetStack ? ref.watch(stackChildrenNotifier(asset)).valueOrNull : null;
    if (stackChildren != null && stackChildren.isNotEmpty) {
      final safeStackIndex = stackIndex.clamp(0, stackChildren.length - 1);
      displayAsset = stackChildren.elementAt(safeStackIndex);
    }

    final isCurrent = currentAsset != null && currentAsset.refersToSameAsset(displayAsset);
    _glanceAt(displayAsset, isCurrent: isCurrent);

    final viewportWidth = MediaQuery.widthOf(context);
    final viewportHeight = MediaQuery.heightOf(context);
    final imageHeight = _getImageHeight(viewportWidth, viewportHeight, displayAsset);

    final detailsOffset = (viewportHeight + imageHeight - kMinInteractiveDimension) / 2;
    final snapTarget = viewportHeight / 3;

    _snapOffset = detailsOffset - snapTarget;

    if (_scrollController.hasClients) {
      _scrollController.snapPosition.snapOffset = _snapOffset;
    }

    final viewIntentFilePath = timelineOrigin == TimelineOrigin.deepLink ? ref.watch(viewIntentFilePathProvider) : null;

    // what could not load without a network is asked for again
    ref.listen(isOfflineProvider, (before, now) {
      if (before?.valueOrNull == true && now.valueOrNull == false) {
        unawaited(_loadAgain(displayAsset, thumbnailSize));
      }
    });

    return Stack(
      children: [
        SingleChildScrollView(
          controller: _scrollController,
          physics: const SnapScrollPhysics(),
          child: ColoredBox(
            color: _showingDetails ? Colors.black : Colors.transparent,
            child: Stack(
              children: [
                SizedBox(
                  width: viewportWidth,
                  height: viewportHeight,
                  child: Listener(
                    onPointerUp: _onRelease,
                    onPointerCancel: _onRelease,
                    child: _buildPhotoView(
                      asset: displayAsset,
                      heroAttributes: isCurrent
                          ? PhotoViewHeroAttributes(tag: '${asset.heroTag}_${widget.heroOffset}')
                          : null,
                      isCurrent: isCurrent,
                      isPlayingMotionVideo: isPlayingMotionVideo && isCurrent && displayAsset.isMotionPhoto,
                      motion: motion,
                      localFilePath: viewIntentFilePath,
                      remoteThumbnailSize: thumbnailSize,
                      isZoomed: isZoomed,
                      alwaysSharp: alwaysSharp,
                    ),
                  ),
                ),
                if (showingOcr && displayAsset.width != null && displayAsset.height != null)
                  Positioned.fill(
                    child: OcrOverlay(
                      asset: displayAsset,
                      imageSize: Size(displayAsset.width!.toDouble(), displayAsset.height!.toDouble()),
                      viewportSize: Size(viewportWidth, viewportHeight),
                      controller: _viewController,
                    ),
                  ),
                IgnorePointer(
                  ignoring: !_showingDetails,
                  child: Column(
                    children: [
                      SizedBox(height: detailsOffset),
                      GestureDetector(
                        onVerticalDragStart: _beginDrag,
                        onVerticalDragUpdate: _updateDrag,
                        onVerticalDragEnd: _endDrag,
                        onVerticalDragCancel: _onDragCancel,
                        child: AnimatedOpacity(
                          opacity: _showingDetails ? 1.0 : 0.0,
                          duration: Durations.short2,
                          child: _showingDetails
                              ? AssetDetails(asset: displayAsset, minHeight: viewportHeight - snapTarget)
                              : SizedBox(height: viewportHeight - snapTarget),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (stackChildren != null && stackChildren.isNotEmpty)
          Positioned(
            left: 0,
            right: 0,
            bottom: context.padding.bottom,
            child: AssetStackRow(stack: stackChildren),
          ),
      ],
    );
  }
}

/// Loads the sharper picture of a photo that stays on the screen: as soon as somebody zooms in, or, if [always], once it
/// has been there for a moment. Photos that are only swiped past don't cost anything.
class SharpWhenAtRest extends StatefulWidget {
  final bool isCurrent;
  final bool isZoomed;
  final bool always;
  final Widget Function(bool isSharp) builder;

  const SharpWhenAtRest({
    super.key,
    required this.isCurrent,
    required this.isZoomed,
    required this.always,
    required this.builder,
  });

  @override
  State<SharpWhenAtRest> createState() => _SharpWhenAtRestState();
}

class _SharpWhenAtRestState extends State<SharpWhenAtRest> {
  static const _rest = Duration(milliseconds: 300);

  Timer? _timer;
  bool _isSharp = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void didUpdateWidget(SharpWhenAtRest oldWidget) {
    super.didUpdateWidget(oldWidget);
    _look();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _look() {
    if (!widget.isCurrent) {
      _timer?.cancel();
      _timer = null;
      _isSharp = false;
    } else if (_isSharp) {
      return;
    } else if (widget.isZoomed) {
      _timer?.cancel();
      _isSharp = true;
    } else if (widget.always) {
      _timer ??= Timer(_rest, () => setState(() => _isSharp = true));
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(_isSharp);
}

// A global key is used for video viewers to prevent them from being
// unnecessarily recreated. They're quite expensive, and maintain internal
// state. This can cause videos to restart multiple times during normal usage,
// like a hero animation.
//
// A plain ValueKey is insufficient, as it does not allow widgets to reparent. A
// GlobalObjectKey is fragile, as it checks if the given objects are identical,
// rather than equal. Hero tags are created with string interpolation, which
// prevents Dart from interning them. As such, hero tags are not identical, even
// if they are equal.
class _NativeVideoViewerKey extends GlobalKey {
  final String value;

  const _NativeVideoViewerKey(this.value) : super.constructor();

  @override
  bool operator ==(Object other) => other is _NativeVideoViewerKey && other.value == value;

  @override
  int get hashCode => value.hashCode;
}
