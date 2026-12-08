import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../core/models/take_edit.dart';
import '../../core/timeline.dart';
import '../common/format.dart';

/// One camera thumbnail: the take time it shows and its file.
class TimelineThumb {
  const TimelineThumb(this.takeTime, this.path);

  final double takeTime;
  final String path;
}

/// Which edge of a clip is being trimmed.
enum TrimEdge { start, end }

/// The editor's timeline. The playhead stays in the middle and the video scrolls under it:
/// a lane for the video (playing or paused), one for the camera clips, and one for zoom
/// keyframes. Tap a clip to select it; drag its edges to trim. Pinch to zoom the timeline.
class EditorTimeline extends StatefulWidget {
  const EditorTimeline({
    super.key,
    required this.clips,
    required this.pieces,
    required this.takeDuration,
    required this.position,
    required this.playing,
    required this.thumbs,
    required this.cameraAspect,
    required this.sourceIsImage,
    required this.sourceKeys,
    required this.cameraKeys,
    required this.selectedClip,
    required this.onScrub,
    required this.onScrubEnd,
    required this.onSelectClip,
    required this.onTrimStart,
    required this.onTrimEnd,
  });

  /// Kept clips (take clock), in order.
  final List<TakeClip> clips;

  /// The source's play and freeze stretches on the output clock.
  final List<OutputPiece> pieces;
  final double takeDuration;

  /// Output-clock seconds.
  final double position;
  final bool playing;
  final List<TimelineThumb> thumbs;
  final double cameraAspect;
  final bool sourceIsImage;

  /// Zoom keyframe times on the take clock.
  final List<double> sourceKeys;
  final List<double> cameraKeys;
  final int? selectedClip;

  /// The user moved the timeline to this output time.
  final ValueChanged<double> onScrub;
  final VoidCallback onScrubEnd;
  final ValueChanged<int?> onSelectClip;
  final VoidCallback onTrimStart;

  /// A trim finished: clip index, edge and the new take time of that edge.
  final void Function(int clip, TrimEdge edge, double takeTime) onTrimEnd;

  @override
  State<EditorTimeline> createState() => _EditorTimelineState();
}

class _EditorTimelineState extends State<EditorTimeline> {
  static const double _rulerH = 20;
  static const double _videoH = 26;
  static const double _cameraH = 54;
  static const double _zoomH = 16;
  static const double _gap = 6;
  static const double _minPps = 6;
  static const double _maxPps = 240;
  static const double _handleW = 22;

  /// Room at both ends of the content so the outer trim handles can be grabbed.
  static const double _margin = _handleW;

  final ScrollController _scroll = ScrollController();
  double _pps = 40;
  bool _userScrolling = false;

  // Pinch to zoom, tracked from raw pointers so it never fights the scroll.
  final Map<int, Offset> _pointers = {};
  double? _pinchStartDistance;
  double _pinchStartPps = 40;

  // A trim in progress: the edge's take time while dragging.
  int? _trimClip;
  TrimEdge? _trimEdge;
  double _trimStartTake = 0;
  double _trimTake = 0;
  double _trimDx = 0;

  List<double> get _starts => clipOutputStarts(widget.clips);
  double get _duration => outputDuration(widget.clips);

  @override
  void didUpdateWidget(EditorTimeline old) {
    super.didUpdateWidget(old);
    if (!_userScrolling && _pinchStartDistance == null) _follow();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the playhead over the current position.
  void _follow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _userScrolling) return;
      final target = (widget.position * _pps).clamp(0.0, _scroll.position.maxScrollExtent);
      if ((_scroll.offset - target).abs() > 0.5) _scroll.jumpTo(target);
    });
  }

  bool _onScroll(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _userScrolling = true;
    } else if (n is ScrollUpdateNotification && _userScrolling) {
      widget.onScrub((_scroll.offset / _pps).clamp(0.0, _duration));
    } else if (n is ScrollEndNotification && _userScrolling) {
      _userScrolling = false;
      widget.onScrubEnd();
    }
    return false;
  }

  void _pointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.position;
    if (_pointers.length == 2) {
      final p = _pointers.values.toList();
      _pinchStartDistance = (p[0] - p[1]).distance;
      _pinchStartPps = _pps;
    }
  }

  void _pointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.position;
    final start = _pinchStartDistance;
    if (start == null || _pointers.length < 2 || start < 1) return;
    final p = _pointers.values.toList();
    final pps = (_pinchStartPps * (p[0] - p[1]).distance / start).clamp(_minPps, _maxPps);
    if ((pps - _pps).abs() < 0.01) return;
    setState(() => _pps = pps);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo((widget.position * _pps).clamp(0.0, _scroll.position.maxScrollExtent));
      }
    });
  }

  void _pointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2) _pinchStartDistance = null;
  }

  int? _clipAtX(double x) {
    final t = x / _pps;
    final starts = _starts;
    for (var i = 0; i < widget.clips.length; i++) {
      if (t >= starts[i] && t < starts[i] + widget.clips[i].duration) return i;
    }
    return null;
  }

  // Output x of a take time inside clip [i] (may lie outside the clip while trimming).
  double _xOfTake(int i, double take) => (_starts[i] + take - widget.clips[i].start) * _pps;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final half = box.maxWidth / 2;
        final contentW = _duration * _pps;
        const height = _rulerH + _videoH + _gap + _cameraH + _gap + _zoomH;
        _follow();
        return SizedBox(
          height: height,
          child: Stack(
            children: [
              Listener(
                onPointerDown: _pointerDown,
                onPointerMove: _pointerMove,
                onPointerUp: _pointerUp,
                onPointerCancel: _pointerUp,
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    physics: _pointers.length >= 2
                        ? const NeverScrollableScrollPhysics()
                        : const ClampingScrollPhysics(),
                    // The content has a margin for the outer trim handles; the padding shrinks
                    // by the same amount so scroll offset = time x pixels per second.
                    padding: EdgeInsets.symmetric(horizontal: half - _margin),
                    child: SizedBox(
                      width: contentW + 2 * _margin,
                      height: height,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (d) {
                          final y = d.localPosition.dy;
                          const top = _rulerH + _videoH + _gap;
                          final onCamera = y >= top && y <= top + _cameraH;
                          final i = onCamera ? _clipAtX(d.localPosition.dx - _margin) : null;
                          widget.onSelectClip(i == widget.selectedClip ? null : i);
                        },
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Positioned(
                              left: _margin,
                              width: contentW,
                              top: 0,
                              bottom: 0,
                              child: CustomPaint(
                                painter: _LanesPainter(
                                  duration: _duration,
                                  pps: _pps,
                                  pieces: widget.pieces,
                                  sourceIsImage: widget.sourceIsImage,
                                  sourceKeys: [
                                    for (final t in widget.sourceKeys) takeToOutput(widget.clips, t),
                                  ],
                                  cameraKeys: [
                                    for (final t in widget.cameraKeys) takeToOutput(widget.clips, t),
                                  ],
                                  rulerH: _rulerH,
                                  videoH: _videoH,
                                  gap: _gap,
                                  cameraH: _cameraH,
                                  zoomH: _zoomH,
                                ),
                              ),
                            ),
                            for (var i = 0; i < widget.clips.length; i++) _clip(i),
                            if (widget.selectedClip != null &&
                                widget.selectedClip! < widget.clips.length) ...[
                              _handle(widget.selectedClip!, TrimEdge.start),
                              _handle(widget.selectedClip!, TrimEdge.end),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Lane icons on the left and the playhead in the middle.
              const Positioned(
                left: 8,
                top: _rulerH + 5,
                child: Icon(Icons.movie_outlined, size: 16, color: Colors.white38),
              ),
              const Positioned(
                left: 8,
                top: _rulerH + _videoH + _gap + _cameraH / 2 - 8,
                child: Icon(Icons.person_outline, size: 16, color: Colors.white38),
              ),
              Positioned(
                left: half - 1,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    width: 2,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(1),
                      boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 3)],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: half + 6,
                top: 1,
                child: IgnorePointer(
                  child: Text(
                    formatDuration(widget.position),
                    style: const TextStyle(fontSize: 11, color: Colors.white70),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _clip(int i) {
    final clip = widget.clips[i];
    final left = _starts[i] * _pps;
    final width = math.max(2.0, clip.duration * _pps);
    final selected = widget.selectedClip == i;
    final tileW = (_cameraH * widget.cameraAspect).clamp(24.0, 96.0);
    final tiles = math.max(1, (width / tileW).ceil());
    final trimming = _trimClip == i;
    return Positioned(
      left: _margin + left + 1,
      width: math.max(1.0, width - 2),
      top: _rulerH + _videoH + _gap,
      height: _cameraH,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: ColoredBox(
              color: const Color(0xFF2A2A30),
              // The last tile may run past the clip's end; the rounded clip cuts it off.
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: 0,
                maxWidth: double.infinity,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var k = 0; k < tiles; k++)
                      SizedBox(
                        width: tileW,
                        height: _cameraH,
                        child: _thumbFor(clip.start + (k + 0.5) * tileW / _pps),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (trimming) _trimShade(i),
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: selected ? Colors.white : Colors.white12,
                  width: selected ? 2 : 1,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Darkens what a trim in progress will remove (or shows what it will add back).
  Widget _trimShade(int i) {
    final clip = widget.clips[i];
    final edgeX = _xOfTake(i, _trimTake) - _starts[i] * _pps;
    final width = clip.duration * _pps;
    final removing = _trimEdge == TrimEdge.start ? edgeX > 0 : edgeX < width;
    if (!removing) return const SizedBox.shrink();
    return Positioned(
      left: _trimEdge == TrimEdge.start ? 0 : edgeX.clamp(0.0, width),
      width: _trimEdge == TrimEdge.start ? edgeX.clamp(0.0, width) : (width - edgeX).clamp(0.0, width),
      top: 0,
      bottom: 0,
      child: const IgnorePointer(child: ColoredBox(color: Color(0xB3000000))),
    );
  }

  Widget _thumbFor(double takeTime) {
    final thumbs = widget.thumbs;
    if (thumbs.isEmpty) return const SizedBox.shrink();
    var best = thumbs.first;
    for (final t in thumbs) {
      if ((t.takeTime - takeTime).abs() < (best.takeTime - takeTime).abs()) best = t;
    }
    if (best.path.isEmpty) return const SizedBox.shrink();
    return Image.file(
      File(best.path),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      cacheHeight: 120,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }

  Widget _handle(int i, TrimEdge edge) {
    final clip = widget.clips[i];
    final active = _trimClip == i && _trimEdge == edge;
    final take = active ? _trimTake : (edge == TrimEdge.start ? clip.start : clip.end);
    final x = _xOfTake(i, take);
    return Positioned(
      left: _margin + x - _handleW / 2,
      width: _handleW,
      top: _rulerH + _videoH + _gap - 4,
      height: _cameraH + 8,
      child: Semantics(
        label: edge == TrimEdge.start ? 'Trim the start' : 'Trim the end',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // Count the drag from where the finger landed, so the handle keeps up with it.
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: (_) {
            widget.onTrimStart();
            setState(() {
              _trimClip = i;
              _trimEdge = edge;
              _trimStartTake = take;
              _trimTake = take;
              _trimDx = 0;
            });
          },
          onHorizontalDragUpdate: (d) {
            _trimDx += d.delta.dx;
            final raw = _trimStartTake + _trimDx / _pps;
            final clips = edge == TrimEdge.start
                ? trimStart(widget.clips, i, raw)
                : trimEnd(widget.clips, i, raw, widget.takeDuration);
            setState(() => _trimTake = edge == TrimEdge.start ? clips[i].start : clips[i].end);
          },
          onHorizontalDragEnd: (_) {
            final t = _trimTake;
            setState(() {
              _trimClip = null;
              _trimEdge = null;
            });
            widget.onTrimEnd(i, edge, t);
          },
          child: Center(
            child: Container(
              width: 10,
              height: _cameraH,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(4),
                boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 3)],
              ),
              child: const Icon(Icons.drag_indicator, size: 10, color: Colors.black54),
            ),
          ),
        ),
      ),
    );
  }
}

class _LanesPainter extends CustomPainter {
  _LanesPainter({
    required this.duration,
    required this.pps,
    required this.pieces,
    required this.sourceIsImage,
    required this.sourceKeys,
    required this.cameraKeys,
    required this.rulerH,
    required this.videoH,
    required this.gap,
    required this.cameraH,
    required this.zoomH,
  });

  final double duration;
  final double pps;
  final List<OutputPiece> pieces;
  final bool sourceIsImage;
  final List<double> sourceKeys;
  final List<double> cameraKeys;
  final double rulerH;
  final double videoH;
  final double gap;
  final double cameraH;
  final double zoomH;

  static const _playColor = Color(0xFF5B6BD6);
  static const _freezeColor = Color(0xFF3A3A44);
  static const sourceKeyColor = Color(0xFFFFB74D);
  static const cameraKeyColor = Color(0xFF4DD0E1);

  @override
  void paint(Canvas canvas, Size size) {
    _ruler(canvas);
    _video(canvas);
    _keys(canvas);
  }

  void _ruler(Canvas canvas) {
    const steps = [0.5, 1.0, 2.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 300.0];
    final step = steps.firstWhere((s) => s * pps >= 64, orElse: () => 600);
    final tick = Paint()..color = Colors.white24;
    for (var t = 0.0; t <= duration + 1e-6; t += step) {
      final x = t * pps;
      canvas.drawLine(Offset(x, rulerH - 6), Offset(x, rulerH), tick);
      final label = TextPainter(
        text: TextSpan(
          text: formatDuration(t),
          style: const TextStyle(fontSize: 9, color: Colors.white38),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, Offset(x + 3, 2));
      final minor = step / 2;
      final mx = (t + minor) * pps;
      if (t + minor < duration) canvas.drawLine(Offset(mx, rulerH - 3), Offset(mx, rulerH), tick);
    }
  }

  void _video(Canvas canvas) {
    final top = rulerH;
    final radius = const Radius.circular(5);
    if (sourceIsImage) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, top, duration * pps, videoH), radius),
        Paint()..color = _playColor.withValues(alpha: 0.75),
      );
      _label(canvas, 'Photo', Offset(6, top + 6));
      return;
    }
    for (final p in pieces) {
      final rect = Rect.fromLTWH(p.start * pps + 0.5, top, math.max(1, (p.end - p.start) * pps - 1), videoH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, radius),
        Paint()..color = p.freeze ? _freezeColor : _playColor.withValues(alpha: 0.75),
      );
      if (p.freeze && rect.width > 22) {
        // Pause bars.
        final c = rect.center;
        final bar = Paint()..color = Colors.white54;
        canvas.drawRect(Rect.fromLTWH(c.dx - 4, c.dy - 5, 3, 10), bar);
        canvas.drawRect(Rect.fromLTWH(c.dx + 1, c.dy - 5, 3, 10), bar);
      }
    }
  }

  void _keys(Canvas canvas) {
    final cy = rulerH + videoH + gap + cameraH + gap + zoomH / 2;
    void diamond(double t, Color color) {
      final c = Offset(t * pps, cy);
      final path = Path()
        ..moveTo(c.dx, c.dy - 5)
        ..lineTo(c.dx + 5, c.dy)
        ..lineTo(c.dx, c.dy + 5)
        ..lineTo(c.dx - 5, c.dy)
        ..close();
      canvas.drawPath(path, Paint()..color = color);
    }

    for (final t in sourceKeys) {
      diamond(t, sourceKeyColor);
    }
    for (final t in cameraKeys) {
      diamond(t, cameraKeyColor);
    }
  }

  void _label(Canvas canvas, String text, Offset at) {
    (TextPainter(
      text: TextSpan(text: text, style: const TextStyle(fontSize: 11, color: Colors.white70)),
      textDirection: TextDirection.ltr,
    )..layout()).paint(canvas, at);
  }

  @override
  bool shouldRepaint(_LanesPainter old) =>
      old.duration != duration ||
      old.pps != pps ||
      old.pieces != pieces ||
      old.sourceIsImage != sourceIsImage ||
      old.sourceKeys.length != sourceKeys.length ||
      old.cameraKeys.length != cameraKeys.length ||
      !_same(old.sourceKeys, sourceKeys) ||
      !_same(old.cameraKeys, cameraKeys);

  static bool _same(List<double> a, List<double> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
