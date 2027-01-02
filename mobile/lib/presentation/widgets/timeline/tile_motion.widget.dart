import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// When photos go or come, the ones that stay slide to their new places and a new one fades in, instead of the grid
/// looking reloaded (the iPhone app does the same, `GridDiff`). Another filter or order is simply shown anew, and so is a
/// change too large to follow.
class TileMotion {
  /// More than this at once is no change anybody could follow
  static const most = 500;
  static const duration = Duration(milliseconds: 260);

  /// How long after a change the tiles move to where they land: the grid takes a few frames to be read again
  static const _settling = Duration(milliseconds: 600);

  /// Where each photo was last painted, in the content of the list (scrolling does not change that)
  final Map<Object, Offset> _places = {};
  Object? _grid;
  int _count = 0;
  Timer? _timer;

  bool get isSettling => _timer?.isActive ?? false;

  /// The grid [grid] has [count] photos now. Opens the time in which tiles move if that is a small change to the same grid.
  void saw(Object grid, int count) {
    if (!identical(grid, _grid)) {
      _grid = grid;
      _places.clear();
      _timer?.cancel();
    } else if (count != _count && (count - _count).abs() <= most && _count > 0) {
      _timer?.cancel();
      _timer = Timer(_settling, () {});
    }
    _count = count;
  }

  void dispose() => _timer?.cancel();
}

class TileMotionScope extends InheritedWidget {
  final TileMotion motion;

  const TileMotionScope({super.key, required this.motion, required super.child});

  static TileMotion? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<TileMotionScope>()?.motion;

  @override
  bool updateShouldNotify(TileMotionScope oldWidget) => motion != oldWidget.motion;
}

/// A tile of the grid. Paints itself apart from the others, and from where it was when the library changes.
class MovingTile extends StatefulWidget {
  final TileMotion motion;

  /// The same for a photo wherever it stands
  final Object tag;
  final Widget child;

  const MovingTile({super.key, required this.motion, required this.tag, required this.child});

  @override
  State<MovingTile> createState() => _MovingTileState();
}

class _MovingTileState extends State<MovingTile> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: TileMotion.duration,
    value: 1,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _start() {
    if (mounted) {
      unawaited(_controller.forward(from: 0));
    }
  }

  @override
  Widget build(BuildContext context) =>
      _Moving(motion: widget.motion, tag: widget.tag, animation: _controller, start: _start, child: widget.child);
}

class _Moving extends SingleChildRenderObjectWidget {
  final TileMotion motion;
  final Object tag;
  final Animation<double> animation;
  final VoidCallback start;

  const _Moving({
    required this.motion,
    required this.tag,
    required this.animation,
    required this.start,
    required super.child,
  });

  @override
  RenderMovingTile createRenderObject(BuildContext context) => RenderMovingTile(motion, tag, animation, start);

  @override
  void updateRenderObject(BuildContext context, RenderMovingTile renderObject) {
    renderObject
      ..motion = motion
      ..tag = tag;
  }
}

class RenderMovingTile extends RenderProxyBox {
  TileMotion motion;
  Object tag;
  final Animation<double> _animation;
  final VoidCallback _start;

  /// Where it comes from, as seen from where it is; null: it is new and fades in
  Offset? _from = Offset.zero;

  /// Painted at the start until the animation runs
  bool _isWaiting = false;

  RenderMovingTile(this.motion, this.tag, this._animation, this._start);

  @override
  bool get isRepaintBoundary => true;

  double get _progress => _isWaiting ? 0 : Curves.easeInOut.transform(_animation.value);

  /// How far from its place it is painted right now
  @visibleForTesting
  Offset get shift => (_from ?? Offset.zero) * (1 - _progress);

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _animation.removeListener(markNeedsPaint);
    super.detach();
  }

  /// Notes where the tile is. After a change of the library, one that has moved starts from where it was.
  void _look() {
    final viewport = RenderAbstractViewport.maybeOf(this);
    if (viewport == null) {
      return;
    }
    final place = Offset(localToGlobal(Offset.zero).dx, viewport.getOffsetToReveal(this, 0).offset);
    final before = motion._places[tag];
    motion._places[tag] = place;
    if (!motion.isSettling || before == place) {
      return;
    }
    _from = before == null ? null : before - place;
    if (!_isWaiting) {
      _isWaiting = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _isWaiting = false;
        _start();
      });
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _look();
    if (_from == null && _progress < 1) {
      context.pushOpacity(offset, (_progress * 255).round(), super.paint);
      return;
    }
    super.paint(context, offset + shift);
  }
}
