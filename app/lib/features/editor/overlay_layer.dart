import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/overlays.dart';

/// Over the preview: the overlays showing now can be tapped to select, dragged to move and
/// pinched to resize. Only their boxes take touches, so the layout gestures below still work.
class OverlayLayer extends StatefulWidget {
  const OverlayLayer({
    super.key,
    required this.overlays,
    required this.takeTime,
    required this.selectedId,
    required this.onSelect,
    required this.onGestureStart,
    required this.onChanged,
  });

  final List<OverlayItem> overlays;
  final double takeTime;
  final String? selectedId;
  final ValueChanged<String> onSelect;
  final VoidCallback onGestureStart;
  final ValueChanged<OverlayItem> onChanged;

  @override
  State<OverlayLayer> createState() => _OverlayLayerState();
}

class _OverlayLayerState extends State<OverlayLayer> {
  OverlayItem? _start;
  Offset _focalStart = Offset.zero;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        return Stack(
          children: [
            for (final o in widget.overlays)
              if (o.visibleAt(widget.takeTime) || o.id == widget.selectedId)
                Positioned.fromRect(
                  rect: overlayRect(o, size),
                  child: _item(o, size),
                ),
          ],
        );
      },
    );
  }

  Widget _item(OverlayItem o, Size size) {
    final selected = o.id == widget.selectedId;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onSelect(o.id),
      onScaleStart: (d) {
        if (!selected) widget.onSelect(o.id);
        widget.onGestureStart();
        _start = o;
        _focalStart = d.focalPoint;
      },
      onScaleUpdate: (d) {
        final start = _start;
        if (start == null) return;
        final delta = d.focalPoint - _focalStart;
        widget.onChanged(start.moved(dx: delta.dx / size.width, dy: delta.dy / size.height, scale: d.scale));
      },
      onScaleEnd: (_) => _start = null,
      child: selected
          ? DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFFFFB74D), width: 2),
                borderRadius: BorderRadius.circular(4),
              ),
            )
          : const SizedBox.expand(),
    );
  }
}

/// Where an overlay sits in a frame of [size], matching the export engine: pictures by their
/// width and shape, text by its font size and wrapping at 90% of the width.
Rect overlayRect(OverlayItem o, Size size) {
  final minSide = math.min(size.width, size.height);
  double w;
  double h;
  if (o.isMedia) {
    w = o.size * size.width;
    h = w / (o.mediaAspect > 0 ? o.mediaAspect : 1);
  } else {
    final font = o.size * minSide;
    final painter = TextPainter(
      text: TextSpan(
        text: o.text.isEmpty ? ' ' : o.text,
        style: TextStyle(fontSize: font, fontWeight: FontWeight.w700, height: 1.15),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width * 0.9);
    final (padX, padY) = switch (o.textLook) {
      TextLook.box => (0.45, 0.25),
      TextLook.outline => (0.2, 0.2),
      TextLook.plain => (0.25, 0.25),
    };
    w = painter.width + 2 * padX * font;
    h = painter.height + 2 * padY * font;
  }
  return Rect.fromCenter(center: Offset(o.cx * size.width, o.cy * size.height), width: w, height: h);
}
