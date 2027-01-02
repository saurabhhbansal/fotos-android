import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/constants/colors.dart';
import 'package:immich_mobile/domain/utils/scrub.dart';

/// The time bar of a video. What a finger does is [ScrubInput]'s; the slider shows the place and is what a screen
/// reader moves.
class ScrubBar extends StatefulWidget {
  /// Where the video is, from 0 to 1
  final double value;

  /// null: nothing can be moved yet
  final ValueChanged<double>? onChanged;

  /// A finger is on the bar, moving at this share of its speed; null once it is gone
  final ValueChanged<double?> onScrub;

  const ScrubBar({super.key, required this.value, required this.onChanged, required this.onScrub});

  @override
  State<ScrubBar> createState() => _ScrubBarState();
}

class _ScrubBarState extends State<ScrubBar> {
  ScrubInput? _input;

  void _down(PointerDownEvent event) {
    final width = context.size?.width;
    if (widget.onChanged == null || _input != null || width == null) {
      return;
    }
    _input = ScrubInput(touch: event.localPosition, width: width, from: widget.value);
    widget.onScrub(1);
  }

  void _move(PointerMoveEvent event) {
    final input = _input;
    if (input == null) {
      return;
    }
    input.move(event.localPosition);
    if (input.hasMoved) {
      widget.onScrub(input.speed);
      widget.onChanged?.call(input.fraction);
    }
  }

  void _end({required bool isCancelled}) {
    final input = _input;
    if (input == null) {
      return;
    }
    _input = null;
    if (!input.hasMoved && !isCancelled) {
      widget.onChanged?.call(input.tapped);
    }
    widget.onScrub(null);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 40,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Slider(
          value: widget.value.clamp(0, 1),
          thumbColor: Colors.white,
          activeColor: Colors.white,
          inactiveColor: whiteOpacity75,
          padding: EdgeInsets.zero,
          onChanged: widget.onChanged,
        ),
        // over the slider, so that a touch does not make it jump
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: (_) => _end(isCancelled: false),
          onPointerCancel: (_) => _end(isCancelled: true),
          // the finger is the bar's alone: moving away from it must not move the page
          child: RawGestureDetector(
            gestures: {
              EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                EagerGestureRecognizer.new,
                (_) {},
              ),
            },
          ),
        ),
      ],
    ),
  );
}
