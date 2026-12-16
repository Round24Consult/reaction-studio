import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/layout_math.dart';
import '../../../core/models/export_preset.dart';
import '../../../core/models/layout_spec.dart';

typedef SourcePaneBuilder = Widget Function(BuildContext context, bool fill);
typedef CameraPaneBuilder = Widget Function(BuildContext context, bool fill, bool mirror);

/// A pinch or drag inside the source window: the gesture, the window's size and whether the
/// picture fills it.
typedef SourceScaleUpdate = void Function(ScaleUpdateDetails details, Size window, bool fill);

/// The output frame at its export shape, with both windows placed by [computePanes].
/// When [editable], the split divider can be dragged and the bubble dragged and pinched.
class ReactionCanvas extends StatefulWidget {
  const ReactionCanvas({
    super.key,
    required this.spec,
    required this.aspect,
    required this.sourceAspect,
    required this.sourceBuilder,
    required this.cameraBuilder,
    this.onSpecChanged,
    this.onSourceTap,
    this.onSourceScaleStart,
    this.onSourceScaleUpdate,
    this.onSourceScaleEnd,
    this.sourceOverlay,
    this.editable = true,
    this.background = Colors.black,
    this.onGestureEnd,
  });

  final LayoutSpec spec;
  final AspectPreset aspect;
  final double sourceAspect;
  final SourcePaneBuilder sourceBuilder;
  final CameraPaneBuilder cameraBuilder;
  final ValueChanged<LayoutSpec>? onSpecChanged;
  final VoidCallback? onSourceTap;

  /// Pinching and dragging inside the source window (not when it is the bubble, which moves).
  final GestureScaleStartCallback? onSourceScaleStart;
  final SourceScaleUpdate? onSourceScaleUpdate;
  final VoidCallback? onSourceScaleEnd;

  /// Drawn on top of the source window (e.g. its side buttons).
  final Widget? sourceOverlay;
  final bool editable;

  /// Behind the windows. Transparent lets the canvas sit over a preview as a gesture layer.
  final Color background;

  /// A divider drag or bubble move/pinch finished.
  final VoidCallback? onGestureEnd;

  @override
  State<ReactionCanvas> createState() => _ReactionCanvasState();
}

class _ReactionCanvasState extends State<ReactionCanvas> {
  LayoutSpec? _gestureStart;
  Offset _focalStart = Offset.zero;
  double _ratioStart = 0.5;
  double _dragStart = 0;

  double get _canvasAspect => widget.aspect.ratio;

  void _emit(LayoutSpec spec) => widget.onSpecChanged?.call(spec);

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: _canvasAspect,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: ColoredBox(
          color: widget.background,
          child: LayoutBuilder(
            builder: (context, box) {
              final size = box.biggest;
              final spec = widget.spec;
              final panes = computePanes(
                spec,
                canvasAspect: _canvasAspect,
                sourceAspect: widget.sourceAspect,
              );
              final minSide = math.min(size.width, size.height);
              final children = <Widget>[
                for (final pane in panes) _buildPane(context, pane, size, minSide),
              ];
              final editable = widget.editable && widget.onSpecChanged != null;
              if (editable && spec.type == LayoutType.splitVertical) {
                children.add(_divider(size, vertical: true));
              } else if (editable && spec.type == LayoutType.splitHorizontal) {
                children.add(_divider(size, vertical: false));
              }
              return Stack(children: children);
            },
          ),
        ),
      ),
    );
  }

  Widget _buildPane(BuildContext context, Pane pane, Size size, double minSide) {
    final rect = Rect.fromLTWH(
      pane.rect.x * size.width,
      pane.rect.y * size.height,
      pane.rect.w * size.width,
      pane.rect.h * size.height,
    );
    final isSource = pane.kind == PaneKind.source;
    Widget content = isSource
        ? widget.sourceBuilder(context, pane.fill)
        : widget.cameraBuilder(context, pane.fill, pane.mirror);
    if (isSource && widget.sourceOverlay != null) {
      content = Stack(fit: StackFit.expand, children: [content, widget.sourceOverlay!]);
    }
    content = ClipRRect(
      borderRadius: BorderRadius.circular(pane.cornerRadius * minSide),
      child: content,
    );
    final editable = widget.editable && widget.onSpecChanged != null;
    if (pane.isBubble && editable) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: isSource ? widget.onSourceTap : null,
        onScaleStart: (d) {
          _gestureStart = widget.spec;
          _focalStart = d.focalPoint;
        },
        onScaleUpdate: (d) {
          final start = _gestureStart;
          if (start == null) return;
          final delta = d.focalPoint - _focalStart;
          _emit(
            transformBubble(
              start,
              dx: delta.dx / size.width,
              dy: delta.dy / size.height,
              scale: d.scale,
              canvasAspect: _canvasAspect,
              sourceAspect: widget.sourceAspect,
            ),
          );
        },
        onScaleEnd: (_) {
          _gestureStart = null;
          _emit(
            snapBubble(widget.spec, canvasAspect: _canvasAspect, sourceAspect: widget.sourceAspect),
          );
          widget.onGestureEnd?.call();
        },
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(pane.cornerRadius * minSide),
            border: Border.all(color: Colors.white38, width: 1),
          ),
          child: content,
        ),
      );
    } else if (isSource && widget.onSourceScaleUpdate != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onSourceTap,
        onScaleStart: widget.onSourceScaleStart,
        onScaleUpdate: (d) => widget.onSourceScaleUpdate!(d, rect.size, pane.fill),
        onScaleEnd: (_) => widget.onSourceScaleEnd?.call(),
        child: content,
      );
    } else if (isSource && widget.onSourceTap != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onSourceTap,
        child: content,
      );
    }
    return Positioned.fromRect(rect: rect, child: content);
  }

  Widget _divider(Size size, {required bool vertical}) {
    const thickness = 36.0;
    final ratio = clampSplit(widget.spec.splitRatio);
    final handle = Container(
      width: vertical ? 46 : 5,
      height: vertical ? 5 : 46,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(3),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 4)],
      ),
    );
    final detector = Semantics(
      label: 'Resize windows',
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: vertical
            ? (d) {
                _ratioStart = ratio;
                _dragStart = d.globalPosition.dy;
              }
            : null,
        onVerticalDragUpdate: vertical
            ? (d) => _emit(
                widget.spec.copyWith(
                  splitRatio: clampSplit(_ratioStart + (d.globalPosition.dy - _dragStart) / size.height),
                ),
              )
            : null,
        onHorizontalDragStart: vertical
            ? null
            : (d) {
                _ratioStart = ratio;
                _dragStart = d.globalPosition.dx;
              },
        onHorizontalDragUpdate: vertical
            ? null
            : (d) => _emit(
                widget.spec.copyWith(
                  splitRatio: clampSplit(_ratioStart + (d.globalPosition.dx - _dragStart) / size.width),
                ),
              ),
        onVerticalDragEnd: vertical ? (_) => widget.onGestureEnd?.call() : null,
        onHorizontalDragEnd: vertical ? null : (_) => widget.onGestureEnd?.call(),
        child: Center(child: handle),
      ),
    );
    return vertical
        ? Positioned(
            left: 0,
            right: 0,
            top: ratio * size.height - thickness / 2,
            height: thickness,
            child: detector,
          )
        : Positioned(
            top: 0,
            bottom: 0,
            left: ratio * size.width - thickness / 2,
            width: thickness,
            child: detector,
          );
  }
}
