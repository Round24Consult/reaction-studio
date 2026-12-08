import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/layout_math.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/take_edit.dart';

/// Drawn over the preview in the Zoom tool: pinch and drag the chosen picture inside its
/// window. The other windows are dimmed.
class ZoomLayer extends StatefulWidget {
  const ZoomLayer({
    super.key,
    required this.panes,
    required this.target,
    required this.value,
    required this.pictureAspect,
    required this.onStart,
    required this.onChanged,
  });

  final List<Pane> panes;
  final PaneKind target;
  final ZoomValue value;

  /// Width / height of the target picture.
  final double pictureAspect;
  final VoidCallback onStart;
  final ValueChanged<ZoomValue> onChanged;

  @override
  State<ZoomLayer> createState() => _ZoomLayerState();
}

class _ZoomLayerState extends State<ZoomLayer> {
  ZoomValue _start = ZoomValue.none;
  Offset _focalStart = Offset.zero;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        final minSide = math.min(size.width, size.height);
        return Stack(
          children: [
            for (final pane in widget.panes)
              Positioned(
                left: pane.rect.x * size.width,
                top: pane.rect.y * size.height,
                width: pane.rect.w * size.width,
                height: pane.rect.h * size.height,
                child: pane.kind == widget.target
                    ? _target(pane, size, minSide)
                    : IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(pane.cornerRadius * minSide),
                          ),
                        ),
                      ),
              ),
          ],
        );
      },
    );
  }

  Widget _target(Pane pane, Size canvas, double minSide) {
    final paneW = pane.rect.w * canvas.width;
    final paneH = pane.rect.h * canvas.height;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onScaleStart: (d) {
        widget.onStart();
        _start = widget.value;
        _focalStart = d.focalPoint;
      },
      onScaleUpdate: (d) {
        final scale = (_start.scale * d.scale).clamp(1.0, ZoomValue.maxScale).toDouble();
        final visible = visibleFraction(
          scale: scale,
          pictureAspect: widget.pictureAspect,
          windowAspect: paneW / math.max(1, paneH),
          fill: pane.fill,
        );
        final delta = d.focalPoint - _focalStart;
        // Dragging right moves the picture right, so the centre moves left (mirrored: right).
        final dir = pane.mirror ? 1.0 : -1.0;
        widget.onChanged(
          ZoomValue(
            scale: scale,
            cx: _start.cx + dir * delta.dx / math.max(1, paneW) * visible.$1,
            cy: _start.cy - delta.dy / math.max(1, paneH) * visible.$2,
          ).clamped(),
        );
      },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(pane.cornerRadius * minSide),
          border: Border.all(color: const Color(0xFFFFB74D), width: 2),
        ),
        child: Align(
          alignment: Alignment.topLeft,
          child: Container(
            margin: const EdgeInsets.all(6),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '${widget.value.scale.toStringAsFixed(1)}x',
              style: const TextStyle(fontSize: 11, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

/// Share of the picture's width and height a window shows at [scale]: fitted windows show
/// the whole magnified part, filled windows crop it to their own shape.
(double, double) visibleFraction({
  required double scale,
  required double pictureAspect,
  required double windowAspect,
  required bool fill,
}) {
  final s = math.max(1.0, scale);
  if (!fill || pictureAspect <= 0 || windowAspect <= 0) return (1 / s, 1 / s);
  return (
    math.min(1.0, windowAspect / pictureAspect) / s,
    math.min(1.0, pictureAspect / windowAspect) / s,
  );
}
