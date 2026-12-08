import 'dart:math' as math;

import 'models/layout_spec.dart';

/// Normalized rectangle (0..1, origin top-left).
class NRect {
  const NRect(this.x, this.y, this.w, this.h);

  final double x;
  final double y;
  final double w;
  final double h;

  double get right => x + w;
  double get bottom => y + h;

  @override
  bool operator ==(Object other) =>
      other is NRect && other.x == x && other.y == y && other.w == w && other.h == h;

  @override
  int get hashCode => Object.hash(x, y, w, h);

  @override
  String toString() =>
      'NRect(${x.toStringAsFixed(3)}, ${y.toStringAsFixed(3)}, ${w.toStringAsFixed(3)}, ${h.toStringAsFixed(3)})';
}

/// A window to draw, in draw order (later panes sit on top).
class Pane {
  const Pane({
    required this.kind,
    required this.rect,
    required this.fill,
    required this.cornerRadius,
    required this.mirror,
    required this.isBubble,
  });

  final PaneKind kind;
  final NRect rect;
  final bool fill;

  /// Share of the frame's shorter side.
  final double cornerRadius;
  final bool mirror;
  final bool isBubble;
}

const double kMinSplit = 0.2;
const double kMaxSplit = 0.8;
const double kMinBubbleWidth = 0.15;
const double kMaxBubbleSide = 0.9;

/// Camera bubbles are 3:4 portrait.
const double kCameraBubbleAspect = 3 / 4;

/// Bubble margin used when snapping to an edge.
const double kBubbleMargin = 0.03;

/// Corner radius of the windows when there is a gap between them (share of the shorter side).
const double kSpacedCornerRadius = 0.035;

double clampSplit(double r) => r.clamp(kMinSplit, kMaxSplit).toDouble();

/// Width / height of the bubble's content.
double bubbleContentAspect(LayoutSpec spec, double sourceAspect) =>
    spec.swap ? kCameraBubbleAspect : sourceAspect.clamp(0.4, 2.5).toDouble();

/// The bubble's rectangle, kept inside the frame and within size limits.
/// [canvasAspect] and [sourceAspect] are width / height.
NRect bubbleRect(LayoutSpec spec, {required double canvasAspect, required double sourceAspect}) {
  final content = bubbleContentAspect(spec, sourceAspect);
  // Height as a share of frame height for a bubble of normalized width w.
  double heightFor(double w) => w * canvasAspect / content;
  double maxWidth = kMaxBubbleSide;
  if (heightFor(maxWidth) > kMaxBubbleSide) {
    maxWidth = kMaxBubbleSide * content / canvasAspect;
  }
  final minWidth = math.min(kMinBubbleWidth, maxWidth);
  final w = spec.pipWidth.clamp(minWidth, maxWidth).toDouble();
  final h = heightFor(w);
  final x = spec.pipX.clamp(0.0, 1.0 - w).toDouble();
  final y = spec.pipY.clamp(0.0, math.max(0.0, 1.0 - h)).toDouble();
  return NRect(x, y, w, h);
}

/// Every window for [spec] in draw order. Used by both the preview and the export, so the
/// exported video matches what was on screen.
List<Pane> computePanes(
  LayoutSpec spec, {
  required double canvasAspect,
  required double sourceAspect,
}) {
  // The gap in each direction: spacing is a share of the shorter side.
  final gap = spec.spacing.clamp(0.0, LayoutSpec.kMaxSpacing).toDouble();
  final gx = canvasAspect >= 1 ? gap / canvasAspect : gap;
  final gy = canvasAspect >= 1 ? gap : gap * canvasAspect;
  final windowRadius = gap > 0 ? kSpacedCornerRadius : 0.0;

  Pane pane(PaneKind kind, NRect rect, {bool bubble = false}) => Pane(
    kind: kind,
    rect: rect,
    fill: kind == PaneKind.source ? spec.sourceFill : spec.cameraFill,
    cornerRadius: bubble ? spec.pipCornerRadius : windowRadius,
    mirror: kind == PaneKind.camera && spec.mirrorCamera,
    isBubble: bubble,
  );
  final first = spec.swap ? PaneKind.camera : PaneKind.source;
  final second = spec.swap ? PaneKind.source : PaneKind.camera;
  final r = clampSplit(spec.splitRatio);
  final whole = NRect(gx, gy, 1 - 2 * gx, 1 - 2 * gy);

  switch (spec.type) {
    case LayoutType.cameraOnly:
      return [pane(PaneKind.camera, whole)];
    case LayoutType.splitVertical:
      return [
        pane(first, NRect(gx, gy, 1 - 2 * gx, r - gy * 1.5)),
        pane(second, NRect(gx, r + gy / 2, 1 - 2 * gx, 1 - r - gy * 1.5)),
      ];
    case LayoutType.splitHorizontal:
      return [
        pane(first, NRect(gx, gy, r - gx * 1.5, 1 - 2 * gy)),
        pane(second, NRect(r + gx / 2, gy, 1 - r - gx * 1.5, 1 - 2 * gy)),
      ];
    case LayoutType.pip:
      final main = spec.swap ? PaneKind.source : PaneKind.camera;
      final bubble = spec.swap ? PaneKind.camera : PaneKind.source;
      return [
        pane(main, whole),
        pane(
          bubble,
          bubbleRect(spec, canvasAspect: canvasAspect, sourceAspect: sourceAspect),
          bubble: true,
        ),
      ];
  }
}

/// Moves and resizes the bubble (pinch scale relative to [start]) and keeps it valid.
LayoutSpec transformBubble(
  LayoutSpec start, {
  required double dx,
  required double dy,
  required double scale,
  required double canvasAspect,
  required double sourceAspect,
}) {
  final startRect = bubbleRect(start, canvasAspect: canvasAspect, sourceAspect: sourceAspect);
  final cx = startRect.x + startRect.w / 2 + dx;
  final cy = startRect.y + startRect.h / 2 + dy;
  final sized = start.copyWith(pipWidth: startRect.w * scale);
  final probe = bubbleRect(
    sized.copyWith(pipX: 0, pipY: 0),
    canvasAspect: canvasAspect,
    sourceAspect: sourceAspect,
  );
  final moved = sized.copyWith(pipWidth: probe.w, pipX: cx - probe.w / 2, pipY: cy - probe.h / 2);
  final rect = bubbleRect(moved, canvasAspect: canvasAspect, sourceAspect: sourceAspect);
  return moved.copyWith(pipX: rect.x, pipY: rect.y, pipWidth: rect.w);
}

/// Snaps the bubble to the nearest side margin when it is close to an edge.
LayoutSpec snapBubble(
  LayoutSpec spec, {
  required double canvasAspect,
  required double sourceAspect,
  double threshold = 0.08,
}) {
  final rect = bubbleRect(spec, canvasAspect: canvasAspect, sourceAspect: sourceAspect);
  final marginY = kBubbleMargin * canvasAspect;
  var x = rect.x;
  var y = rect.y;
  if (rect.x < threshold) x = kBubbleMargin;
  if (1 - rect.right < threshold) x = 1 - rect.w - kBubbleMargin;
  if (rect.y < threshold) y = marginY;
  if (1 - rect.bottom < threshold) y = 1 - rect.h - marginY;
  final snapped = spec.copyWith(pipX: x, pipY: y, pipWidth: rect.w);
  final fixed = bubbleRect(snapped, canvasAspect: canvasAspect, sourceAspect: sourceAspect);
  return snapped.copyWith(pipX: fixed.x, pipY: fixed.y);
}
