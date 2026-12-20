import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/layout_math.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/take_edit.dart';
import '../../core/zoom_math.dart';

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
        widget.onChanged(
          gestureZoom(
            _start,
            scale: d.scale,
            delta: d.focalPoint - _focalStart,
            window: Size(paneW, paneH),
            pictureAspect: widget.pictureAspect,
            fill: pane.fill,
            mirror: pane.mirror,
          ),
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
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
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
