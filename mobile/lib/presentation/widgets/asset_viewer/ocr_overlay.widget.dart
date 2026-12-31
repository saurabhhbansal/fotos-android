import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/picture_text.model.dart';
import 'package:immich_mobile/domain/utils/text_links.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/text_link_sheet.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/picture_text.provider.dart';
import 'package:immich_mobile/widgets/photo_view/photo_view.dart';

class OcrOverlay extends ConsumerStatefulWidget {
  final BaseAsset asset;
  final Size imageSize;
  final Size viewportSize;
  final PhotoViewControllerBase? controller;

  const OcrOverlay({
    super.key,
    required this.asset,
    required this.imageSize,
    required this.viewportSize,
    this.controller,
  });

  @override
  ConsumerState<OcrOverlay> createState() => _OcrOverlayState();
}

class _OcrOverlayState extends ConsumerState<OcrOverlay> {
  // Current transform read from the PhotoView controller.
  // Null until the controller has emitted at least one real event or until
  // we can seed a reliable value from controller.value on init.
  PhotoViewControllerValue? _controllerValue;
  StreamSubscription<PhotoViewControllerValue>? _controllerSub;

  @override
  void initState() {
    super.initState();
    _attachController(widget.controller);
  }

  @override
  void didUpdateWidget(OcrOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _detachController();
      _attachController(widget.controller);
    }
  }

  @override
  void dispose() {
    _detachController();
    super.dispose();
  }

  void _attachController(PhotoViewControllerBase? controller) {
    if (controller == null) {
      return;
    }

    // Seed with the current value only when scaleBoundaries is already set.
    // Before the image finishes loading, PhotoView uses childSize = outerSize
    // (viewport) as a placeholder, which sets scale = 1.0.  That placeholder
    // is wrong for any image that doesn't exactly fill the viewport.
    // Once scaleBoundaries is set the value is trustworthy (the image has rendered
    // at least one frame and setScaleInvisibly has been called with the real
    // initial/zoomed scale).
    if (controller.scaleBoundaries != null) {
      _controllerValue = controller.value;
    }

    _controllerSub = controller.outputStateStream.listen((value) {
      if (mounted) {
        setState(() => _controllerValue = value);
      }
    });
  }

  void _detachController() {
    unawaited(_controllerSub?.cancel());
    _controllerSub = null;
  }

  @override
  Widget build(BuildContext context) {
    final text = ref.watch(pictureTextProvider((asset: widget.asset, size: widget.viewportSize))).valueOrNull;
    if (text == null || text.isEmpty) {
      return const SizedBox.shrink();
    }
    // The size of the picture as it is drawn, which can be a smaller one than the photo itself: PhotoView's scale and
    // position mean that one.
    final image = widget.controller?.scaleBoundaries?.childSize ?? widget.imageSize;
    final viewport = widget.viewportSize;
    final scale = _controllerValue?.scale ?? math.min(viewport.width / image.width, viewport.height / image.height);
    final position = _controllerValue?.position ?? Offset.zero;
    final size = image * scale;
    return PictureTextLayer(text: text, picture: (viewport.center(position) - size.center(Offset.zero)) & size);
  }
}

/// The text of a picture right on it, so that it can be marked over several lines and copied. Addresses and codes can be
/// tapped. [picture] is where the picture is on the screen.
class PictureTextLayer extends StatefulWidget {
  final PictureText text;
  final Rect picture;

  const PictureTextLayer({super.key, required this.text, required this.picture});

  @override
  State<PictureTextLayer> createState() => _PictureTextLayerState();
}

class _PictureTextLayerState extends State<PictureTextLayer> {
  final _area = GlobalKey<SelectionAreaState>();
  final _lines = _LinesDelegate();

  @override
  void dispose() {
    _lines.dispose();
    super.dispose();
  }

  List<Offset> _onScreen(PictureMark mark) => [
    for (final corner in mark.corners)
      widget.picture.topLeft + corner.scale(widget.picture.width, widget.picture.height),
  ];

  @override
  Widget build(BuildContext context) {
    final lines = [for (final line in widget.text.lines) (text: line.text, quad: _onScreen(line))];
    final codes = [for (final code in widget.text.codes) (text: code.text, quad: _onScreen(code))];
    final quads = [for (final mark in lines.followedBy(codes)) mark.quad];
    bool isText(Offset place) => quads.any((quad) => (Path()..addPolygon(quad, true)).contains(place));
    return ClipRect(
      child: Listener(
        behavior: HitTestBehavior.translucent,
        // a touch beside the text ends the selection
        onPointerDown: (event) {
          if (!isText(event.localPosition)) {
            _area.currentState?.selectableRegion.clearSelection();
          }
        },
        child: _SeeThrough(
          isText: isText,
          child: Stack(
            fit: StackFit.expand,
            children: [
              IgnorePointer(
                child: CustomPaint(painter: _ScrimPainter(quads: quads)),
              ),
              SelectionArea(
                key: _area,
                child: SelectionContainer(
                  delegate: _lines,
                  child: Stack(
                    children: [
                      for (final (i, line) in lines.indexed) _Line(key: ValueKey(i), text: line.text, quad: line.quad),
                    ],
                  ),
                ),
              ),
              for (final code in codes) _Code(text: code.text, quad: code.quad),
            ],
          ),
        ),
      ),
    );
  }
}

/// Copies each line as a line of its own.
class _LinesDelegate extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final parts = [for (final line in selectables) ?line.getSelectedContent()?.plainText];
    return parts.isEmpty ? null : SelectedContent(plainText: parts.join('\n'));
  }
}

/// Touches beside the text are for the photo below alone. It feels those on the text as well, so that it can be moved and
/// zoomed everywhere.
class _SeeThrough extends SingleChildRenderObjectWidget {
  final bool Function(Offset place) isText;

  const _SeeThrough({required this.isText, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSeeThrough(isText);

  @override
  void updateRenderObject(BuildContext context, _RenderSeeThrough renderObject) => renderObject.isText = isText;
}

class _RenderSeeThrough extends RenderProxyBox {
  bool Function(Offset place) isText;

  _RenderSeeThrough(this.isText);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (isText(position)) {
      super.hitTest(result, position: position);
    }
    return false;
  }
}

/// A place on the picture that is turned as the text there: the middle of the four corners, and the lengths of its sides
class _Turned extends StatelessWidget {
  final List<Offset> quad;
  final Widget child;

  const _Turned({required this.quad, required this.child});

  @override
  Widget build(BuildContext context) {
    final [a, b, c, d] = quad;
    final width = math.max(1.0, ((b - a).distance + (c - d).distance) / 2);
    final height = math.max(1.0, ((d - a).distance + (c - b).distance) / 2);
    final middle = (a + b + c + d) / 4;
    return Positioned(
      left: middle.dx - width / 2,
      top: middle.dy - height / 2,
      width: width,
      height: height,
      child: Transform.rotate(angle: (b - a).direction, child: child),
    );
  }
}

class _Line extends StatefulWidget {
  final String text;
  final List<Offset> quad;

  const _Line({super.key, required this.text, required this.quad});

  @override
  State<_Line> createState() => _LineState();
}

class _LineState extends State<_Line> {
  var _links = <(TextLink, TapGestureRecognizer)>[];

  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void didUpdateWidget(_Line oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _forget();
      _find();
    }
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  void _find() => _links = [
    for (final link in findLinks(widget.text))
      (link, TapGestureRecognizer()..onTap = () => unawaited(showTextLink(context, link))),
  ];

  void _forget() {
    for (final (_, recognizer) in _links) {
      recognizer.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final spans = <TextSpan>[];
    var at = 0;
    for (final (link, recognizer) in _links) {
      spans
        ..add(TextSpan(text: widget.text.substring(at, link.start)))
        ..add(
          TextSpan(
            text: widget.text.substring(link.start, link.end),
            recognizer: recognizer,
            style: TextStyle(
              decoration: TextDecoration.underline,
              decorationColor: context.colorScheme.primary,
              decorationThickness: 2,
            ),
          ),
        );
      at = link.end;
    }
    spans.add(TextSpan(text: widget.text.substring(at)));
    return _Turned(
      quad: widget.quad,
      // the letters are those of the picture, and only the selection and the addresses are drawn
      child: FittedBox(
        fit: BoxFit.fill,
        child: Text.rich(
          TextSpan(children: spans),
          maxLines: 1,
          softWrap: false,
          textScaler: TextScaler.noScaling,
          style: const TextStyle(fontSize: 24, height: 1.2, color: Colors.transparent),
        ),
      ),
    );
  }
}

class _Code extends StatelessWidget {
  final String text;
  final List<Offset> quad;

  const _Code({required this.text, required this.quad});

  @override
  Widget build(BuildContext context) => _Turned(
    quad: quad,
    child: Semantics(
      button: true,
      label: context.t.photo_text_code_title,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(showTextLink(context, readCode(text))),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: context.colorScheme.primary, width: 3),
            borderRadius: const BorderRadius.all(Radius.circular(8)),
          ),
        ),
      ),
    ),
  );
}

/// Darkens everything but the text
class _ScrimPainter extends CustomPainter {
  final List<List<Offset>> quads;

  const _ScrimPainter({required this.quads});

  @override
  void paint(Canvas canvas, Size size) {
    var path = Path()..addRect(Offset.zero & size);
    final text = Path();
    for (final quad in quads) {
      text.addPolygon(quad, true);
    }
    path = Path.combine(PathOperation.difference, path, text);
    canvas.drawPath(path, Paint()..color = Colors.black54);
  }

  @override
  bool shouldRepaint(_ScrimPainter oldDelegate) => true;
}
