import 'dart:math' as math;
import 'dart:ui';

import 'models/take_edit.dart';

/// How a zoomed picture sits in its window. The export engine does the same
/// (ZoomMath and place in ComposerCore.swift).
///
/// At scale 1 a filled window shows the part of the picture of its own shape, and a fitted one
/// the whole picture with bands beside it. Zooming magnifies around the picture point (cx, cy),
/// which sits at the window's centre, so a fitted picture grows into its bands and a filled one
/// can be moved along the side that is cropped.

/// Share of the picture's width and height the window shows: up to 1 when the picture overflows
/// the window on that side, more than 1 when bands show beside it.
(double, double) visibleFraction({
  required double scale,
  required double pictureAspect,
  required double windowAspect,
  required bool fill,
}) {
  final s = math.max(1.0, scale);
  if (pictureAspect <= 0 || windowAspect <= 0) return (1 / s, 1 / s);
  final w = windowAspect / pictureAspect;
  final h = pictureAspect / windowAspect;
  return fill ? (math.min(1.0, w) / s, math.min(1.0, h) / s) : (math.max(1.0, w) / s, math.max(1.0, h) / s);
}

/// The zoom with its centre moved where the window stays sensible: when the picture overflows the
/// window on a side, no gap opens on that side; when it is smaller, it stays wholly inside.
ZoomValue zoomInWindow(
  ZoomValue value, {
  required double pictureAspect,
  required double windowAspect,
  required bool fill,
}) {
  final v = value.clamped();
  final (vw, vh) = visibleFraction(
    scale: v.scale,
    pictureAspect: pictureAspect,
    windowAspect: windowAspect,
    fill: fill,
  );
  double keep(double c, double span) {
    final half = span / 2;
    return c.clamp(math.min(half, 1 - half), math.max(half, 1 - half)).toDouble();
  }

  return ZoomValue(scale: v.scale, cx: keep(v.cx, vw), cy: keep(v.cy, vh));
}

/// The zoom after a pinch or drag that began at [start]: [scale] is the pinch's factor and
/// [delta] how far the fingers moved, in a window of [window] points. The picture follows the
/// fingers (mirrored windows too).
ZoomValue gestureZoom(
  ZoomValue start, {
  required double scale,
  required Offset delta,
  required Size window,
  required double pictureAspect,
  required bool fill,
  bool mirror = false,
}) {
  final s = (start.scale * scale).clamp(1.0, ZoomValue.maxScale).toDouble();
  final windowAspect = window.width / math.max(1.0, window.height);
  final (vw, vh) = visibleFraction(scale: s, pictureAspect: pictureAspect, windowAspect: windowAspect, fill: fill);
  // Dragging right moves the picture right, so the centre moves left (mirrored: right).
  final dir = mirror ? 1.0 : -1.0;
  return zoomInWindow(
    ZoomValue(
      scale: s,
      cx: start.cx + dir * delta.dx / math.max(1.0, window.width) * vw,
      cy: start.cy - delta.dy / math.max(1.0, window.height) * vh,
    ),
    pictureAspect: pictureAspect,
    windowAspect: windowAspect,
    fill: fill,
  );
}

/// Where the picture goes in a window of [window] points: its rectangle, which may reach past the
/// window (the window clips it). Matches the export.
Rect placedPicture({required Size window, required Size picture, required bool fill, ZoomValue zoom = ZoomValue.none}) {
  if (window.isEmpty || picture.isEmpty) return Offset.zero & window;
  final base = fill
      ? math.max(window.width / picture.width, window.height / picture.height)
      : math.min(window.width / picture.width, window.height / picture.height);
  final z = zoomInWindow(
    zoom,
    pictureAspect: picture.width / picture.height,
    windowAspect: window.width / window.height,
    fill: fill,
  );
  final w = picture.width * base * z.scale;
  final h = picture.height * base * z.scale;
  return Rect.fromLTWH(window.width / 2 - z.cx * w, window.height / 2 - z.cy * h, w, h);
}
