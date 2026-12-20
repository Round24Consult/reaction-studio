import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../core/models/audio_items.dart';
import '../../core/models/effects.dart';
import '../../core/models/overlays.dart';
import '../../core/models/take_edit.dart';
import '../../core/timeline.dart';
import '../common/format.dart';

/// One camera thumbnail: the take time it shows and its file.
class TimelineThumb {
  const TimelineThumb(this.takeTime, this.path);

  final double takeTime;
  final String path;
}

/// An added sound on the timeline (output clock).
class TimelineSound {
  const TimelineSound(this.id, this.start, this.end, this.name, this.kind);

  final String id;
  final double start;
  final double end;
  final String name;
  final AudioKind kind;
}

/// An effect on the timeline (output clock).
class TimelineEffect {
  const TimelineEffect(this.id, this.start, this.end, this.kind);

  final String id;
  final double start;
  final double end;
  final EffectKind kind;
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
    this.standalone = false,
    required this.sourceIsImage,
    this.whistleMarkers = const [],
    required this.sourceKeys,
    required this.cameraKeys,
    required this.selectedClip,
    required this.onScrub,
    required this.onScrubEnd,
    required this.onSelectClip,
    required this.onTrimStart,
    required this.onTrimEnd,
    this.cues = const [],
    this.overlays = const [],
    this.selectedOverlay,
    this.onSelectOverlay,
    this.onSelectVideo,
    this.videoHighlights = const [],
    this.sounds = const [],
    this.selectedSound,
    this.onSelectSound,
    this.effects = const [],
    this.selectedEffect,
    this.onSelectEffect,
    this.cuts = const [],
    this.onCover,
    this.coverPath,
  });

  final VoidCallback? onCover;
  final String? coverPath;

  /// Effects, on the output clock.
  final List<TimelineEffect> effects;
  final String? selectedEffect;
  final ValueChanged<String?>? onSelectEffect;

  /// Output times of the cuts that get a transition (marked on the camera lane).
  final List<double> cuts;

  /// Added sounds, on the output clock.
  final List<TimelineSound> sounds;
  final String? selectedSound;
  final ValueChanged<String?>? onSelectSound;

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
  final bool standalone;
  final bool sourceIsImage;

  /// Zoom keyframe times on the take clock.
  final List<(double,double)> whistleMarkers;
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

  /// Captions shown (take clock).
  final List<CaptionCue> cues;
  final List<OverlayItem> overlays;
  final String? selectedOverlay;
  final ValueChanged<String?>? onSelectOverlay;

  /// The video's strip was tapped at this output time.
  final ValueChanged<double>? onSelectVideo;

  /// Output-clock stretches of the video strip to outline (the selected part).
  final List<(double, double)> videoHighlights;

  @override
  State<EditorTimeline> createState() => _EditorTimelineState();
}

class _EditorTimelineState extends State<EditorTimeline> {
  static const double _rulerH = 20;
  double get _videoH => widget.standalone ? 0 : 26;
  static const double _cameraH = 54;
  static const double _zoomH = 16;
  static const double _captionH = 16;
  static const double _rowH = 18;
  static const int _maxRows = 3;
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

  // Lanes below the camera, top to bottom: captions, overlays, zoom keys.
  double get _belowCamera => _rulerH + _videoH + _gap + _cameraH + _gap;
  double get _captionsTop => _belowCamera;
  double get _captionsSpace => widget.cues.isEmpty ? 0 : _captionH + _gap;
  double get _overlaysTop => _captionsTop + _captionsSpace;
  List<int> get _rows => [for (final r in overlayRows(widget.overlays)) math.min(r, _maxRows - 1)];
  int get _rowCount => widget.overlays.isEmpty ? 0 : _rows.reduce(math.max) + 1;
  double get _overlaysSpace => _rowCount == 0 ? 0 : _rowCount * _rowH + _gap;
  double get _soundsTop => _overlaysTop + _overlaysSpace;
  List<int> get _soundRows => [
    for (final r in packRows([for (final s in widget.sounds) (s.start, s.end)])) math.min(r, _maxRows - 1),
  ];
  int get _soundRowCount => widget.sounds.isEmpty ? 0 : _soundRows.reduce(math.max) + 1;
  double get _soundsSpace => _soundRowCount == 0 ? 0 : _soundRowCount * _rowH + _gap;
  double get _effectsTop => _soundsTop + _soundsSpace;
  List<int> get _effectRows => [
    for (final r in packRows([for (final e in widget.effects) (e.start, e.end)])) math.min(r, _maxRows - 1),
  ];
  int get _effectRowCount => widget.effects.isEmpty ? 0 : _effectRows.reduce(math.max) + 1;
  double get _effectsSpace => _effectRowCount == 0 ? 0 : _effectRowCount * _rowH + _gap;
  double get _zoomTop => _effectsTop + _effectsSpace;

  String? _effectAt(double x, int row) {
    final t = x / _pps;
    final rows = _effectRows;
    for (var i = widget.effects.length - 1; i >= 0; i--) {
      final e = widget.effects[i];
      if (rows[i] != row) continue;
      if (t >= e.start && t <= math.max(e.start + 0.3, e.end)) return e.id;
    }
    return null;
  }

  String? _soundAt(double x, int row) {
    final t = x / _pps;
    final rows = _soundRows;
    for (var i = widget.sounds.length - 1; i >= 0; i--) {
      final s = widget.sounds[i];
      if (rows[i] != row) continue;
      if (t >= s.start && t <= math.max(s.start + 0.3, s.end)) return s.id;
    }
    return null;
  }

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

  String? _overlayAt(double x, int row) {
    final t = x / _pps;
    final rows = _rows;
    for (var i = widget.overlays.length - 1; i >= 0; i--) {
      final o = widget.overlays[i];
      if (rows[i] != row) continue;
      final start = takeToOutput(widget.clips, o.start);
      final end = math.max(start + 0.3, takeToOutput(widget.clips, o.end));
      if (t >= start && t <= end) return o.id;
    }
    return null;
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
        final height = _zoomTop + _zoomH;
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
                    padding: EdgeInsets.only(right: half - _margin),
                    child: Row(children: [
                      SizedBox(
                        width: half - _margin,
                        height: height,
                        child: widget.onCover == null ? null : Align(
                          alignment: Alignment.topRight,
                          child: Padding(
                            padding: const EdgeInsets.only(top: _rulerH + 6, right: 4),
                            child: _CoverTile(path: widget.coverPath, onTap: widget.onCover!),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: contentW + 2 * _margin,
                        height: height,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (d) {
                            final y = d.localPosition.dy;
                            final x = d.localPosition.dx - _margin;
                            if (y >= _rulerH && y < _rulerH + _videoH && widget.onSelectVideo != null) {
                              widget.onSelectVideo!((x / _pps).clamp(0.0, _duration));
                              return;
                            }
                            if (y >= _overlaysTop && y < _overlaysTop + _rowCount * _rowH) {
                              final row = ((y - _overlaysTop) / _rowH).floor();
                              final hit = _overlayAt(x, row);
                              widget.onSelectOverlay?.call(hit == widget.selectedOverlay ? null : hit);
                              return;
                            }
                            if (y >= _soundsTop && y < _soundsTop + _soundRowCount * _rowH) {
                              final row = ((y - _soundsTop) / _rowH).floor();
                              final hit = _soundAt(x, row);
                              widget.onSelectSound?.call(hit == widget.selectedSound ? null : hit);
                              return;
                            }
                            if (y >= _effectsTop && y < _effectsTop + _effectRowCount * _rowH) {
                              final row = ((y - _effectsTop) / _rowH).floor();
                              final hit = _effectAt(x, row);
                              widget.onSelectEffect?.call(hit == widget.selectedEffect ? null : hit);
                              return;
                            }
                            final top = _rulerH + _videoH + _gap;
                            final onCamera = y >= top && y <= top + _cameraH;
                            final i = onCamera ? _clipAtX(x) : null;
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
                                    whistleMarkers: widget.whistleMarkers,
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
                                    zoomTop: _zoomTop,
                                    cues: [
                                      for (final c in widget.cues)
                                        (takeToOutput(widget.clips, c.start), takeToOutput(widget.clips, c.end), c.text),
                                    ],
                                    captionsTop: _captionsTop,
                                    captionH: _captionH,
                                    bars: [
                                      for (var i = 0; i < widget.overlays.length; i++)
                                        _Bar(
                                          takeToOutput(widget.clips, widget.overlays[i].start),
                                          takeToOutput(widget.clips, widget.overlays[i].end),
                                          _rows[i],
                                          widget.overlays[i],
                                          widget.overlays[i].id == widget.selectedOverlay,
                                        ),
                                    ],
                                    overlaysTop: _overlaysTop,
                                    rowH: _rowH,
                                    highlights: widget.videoHighlights,
                                    sounds: [
                                      for (var i = 0; i < widget.sounds.length; i++)
                                        (widget.sounds[i], _soundRows[i], widget.sounds[i].id == widget.selectedSound),
                                    ],
                                    soundsTop: _soundsTop,
                                    effects: [
                                      for (var i = 0; i < widget.effects.length; i++)
                                        (widget.effects[i], _effectRows[i], widget.effects[i].id == widget.selectedEffect),
                                    ],
                                    effectsTop: _effectsTop,
                                    cuts: widget.cuts,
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
                    ]),
                  ),
                ),
              ),
              // Lane icons on the left and the playhead in the middle.
              if (!widget.standalone) const Positioned(
                left: 8,
                top: _rulerH + 5,
                child: Icon(Icons.movie_outlined, size: 16, color: Colors.white38),
              ),
              Positioned(
                left: 8,
                top: _rulerH + _videoH + _gap + _cameraH / 2 - 8,
                child: Icon(widget.standalone ? Icons.movie_outlined : Icons.person_outline, size: 16, color: Colors.white38),
              ),
              if (widget.cues.isNotEmpty)
                Positioned(
                  left: 8,
                  top: _captionsTop,
                  child: const Icon(Icons.subtitles_outlined, size: 15, color: Colors.white38),
                ),
              if (_rowCount > 0)
                Positioned(
                  left: 8,
                  top: _overlaysTop + 1,
                  child: const Icon(Icons.layers_outlined, size: 15, color: Colors.white38),
                ),
              if (_soundRowCount > 0)
                Positioned(
                  left: 8,
                  top: _soundsTop + 1,
                  child: const Icon(Icons.music_note_outlined, size: 15, color: Colors.white38),
                ),
              if (_effectRowCount > 0)
                Positioned(
                  left: 8,
                  top: _effectsTop + 1,
                  child: const Icon(Icons.auto_awesome_outlined, size: 15, color: Colors.white38),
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
    required this.whistleMarkers,
    required this.sourceKeys,
    required this.cameraKeys,
    required this.rulerH,
    required this.videoH,
    required this.gap,
    required this.cameraH,
    required this.zoomH,
    required this.zoomTop,
    required this.cues,
    required this.captionsTop,
    required this.captionH,
    required this.bars,
    required this.overlaysTop,
    required this.rowH,
    required this.highlights,
    this.sounds = const [],
    this.soundsTop = 0,
    this.effects = const [],
    this.effectsTop = 0,
    this.cuts = const [],
  });

  /// (effect, row, selected)
  final List<(TimelineEffect, int, bool)> effects;
  final double effectsTop;
  final List<double> cuts;

  /// (sound, row, selected)
  final List<(TimelineSound, int, bool)> sounds;
  final double soundsTop;

  final List<(double, double)> highlights;
  final double zoomTop;

  /// (output start, output end, text)
  final List<(double, double, String)> cues;
  final double captionsTop;
  final double captionH;
  final List<_Bar> bars;
  final double overlaysTop;
  final double rowH;

  final double duration;
  final double pps;
  final List<OutputPiece> pieces;
  final bool sourceIsImage;
  final List<(double,double)> whistleMarkers;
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

  static const _textColor = Color(0xFF8E6BE8);
  static const _imageColor = Color(0xFF2FA7A0);
  static const _videoColor = Color(0xFFE0883A);

  @override
  void paint(Canvas canvas, Size size) {
    _ruler(canvas);
    if (videoH > 0) _video(canvas);
    _captions(canvas);
    _overlays(canvas);
    _sounds(canvas);
    _effects(canvas);
    _cuts(canvas);
    _keys(canvas);
  }

  static const _effectColor2 = Color(0xFFC9A227);

  void _effects(Canvas canvas) {
    for (final (effect, row, selected) in effects) {
      final top = effectsTop + row * rowH;
      final rect = Rect.fromLTWH(effect.start * pps + 0.5, top + 1, math.max(8, (effect.end - effect.start) * pps - 1), rowH - 2);
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rrect, Paint()..color = _effectColor2.withValues(alpha: 0.85));
      if (selected) {
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      if (rect.width > 20) {
        canvas.save();
        canvas.clipRect(rect.deflate(2));
        (TextPainter(
          text: TextSpan(text: effect.kind.label, style: const TextStyle(fontSize: 10, color: Colors.black87)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout()).paint(canvas, Offset(rect.left + 5, rect.top + 2));
        canvas.restore();
      }
    }
  }

  /// A small diamond on each cut that gets a transition.
  void _cuts(Canvas canvas) {
    final y = rulerH + videoH + gap - 3;
    for (final c in cuts) {
      final x = c * pps;
      final path = Path()
        ..moveTo(x, y - 4)
        ..lineTo(x + 4, y)
        ..lineTo(x, y + 4)
        ..lineTo(x - 4, y)
        ..close();
      canvas.drawPath(path, Paint()..color = _effectColor2);
    }
  }

  static const _musicColor = Color(0xFF3F9E5A);
  static const _effectColor = Color(0xFFB0457A);
  static const _voiceColor = Color(0xFF3C7FC4);

  void _sounds(Canvas canvas) {
    for (final (sound, row, selected) in sounds) {
      final top = soundsTop + row * rowH;
      final rect = Rect.fromLTWH(sound.start * pps + 0.5, top + 1, math.max(8, (sound.end - sound.start) * pps - 1), rowH - 2);
      final color = switch (sound.kind) {
        AudioKind.music || AudioKind.extracted => _musicColor,
        AudioKind.effect => _effectColor,
        AudioKind.voiceover || AudioKind.speech => _voiceColor,
      };
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rrect, Paint()..color = color.withValues(alpha: 0.85));
      // A light wave pattern, so sounds read as sound at a glance.
      final wave = Paint()
        ..color = Colors.white24
        ..strokeWidth = 1;
      for (var x = rect.left + 3; x < rect.right - 2; x += 4) {
        final h = (rowH - 8) * (0.35 + 0.65 * ((math.sin(x * 0.37) + math.sin(x * 0.11)) / 4 + 0.5));
        canvas.drawLine(Offset(x, rect.center.dy - h / 2), Offset(x, rect.center.dy + h / 2), wave);
      }
      if (selected) {
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      if (rect.width > 20) {
        canvas.save();
        canvas.clipRect(rect.deflate(2));
        (TextPainter(
          text: TextSpan(text: sound.name, style: const TextStyle(fontSize: 10, color: Colors.white)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout()).paint(canvas, Offset(rect.left + 5, rect.top + 2));
        canvas.restore();
      }
    }
  }

  void _captions(Canvas canvas) {
    for (final (start, end, text) in cues) {
      final rect = Rect.fromLTWH(start * pps + 0.5, captionsTop, math.max(2, (end - start) * pps - 1), captionH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()..color = const Color(0xFF44444E),
      );
      if (rect.width > 24) {
        canvas.save();
        canvas.clipRect(rect.deflate(2));
        (TextPainter(
          text: TextSpan(text: text, style: const TextStyle(fontSize: 9, color: Colors.white70)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout()).paint(canvas, Offset(rect.left + 4, rect.top + 2));
        canvas.restore();
      }
    }
  }

  void _overlays(Canvas canvas) {
    for (final b in bars) {
      final top = overlaysTop + b.row * rowH;
      final rect = Rect.fromLTWH(b.start * pps + 0.5, top + 1, math.max(8, (b.end - b.start) * pps - 1), rowH - 2);
      final color = switch (b.item.type) {
        OverlayType.text => _textColor,
        OverlayType.image => _imageColor,
        OverlayType.video => _videoColor,
      };
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rrect, Paint()..color = color.withValues(alpha: 0.85));
      if (b.selected) {
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      final label = switch (b.item.type) {
        OverlayType.text => b.item.text,
        OverlayType.image => 'Picture',
        OverlayType.video => 'Video',
      };
      if (rect.width > 20) {
        canvas.save();
        canvas.clipRect(rect.deflate(2));
        (TextPainter(
          text: TextSpan(text: label, style: const TextStyle(fontSize: 10, color: Colors.white)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout()).paint(canvas, Offset(rect.left + 5, rect.top + 2));
        canvas.restore();
      }
    }
  }

  void _ruler(Canvas canvas) {
    final marker = Paint()..color = Colors.amberAccent;
    for (final (a,b) in whistleMarkers) {
      if (b > a) canvas.drawRect(Rect.fromLTRB(a*pps,rulerH-3,b*pps,rulerH),marker);
    }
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
      } else if (!p.freeze && p.speed != 1 && rect.width > 22) {
        final speed = p.speed == p.speed.roundToDouble() ? p.speed.toInt().toString() : p.speed.toString();
        _label(canvas, '$speed×', Offset(rect.left + 5, top + 6));
      }
    }
    final outline = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final (start, end) in highlights) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(start * pps + 1, top + 1, math.max(2, (end - start) * pps - 2), videoH - 2), radius),
        outline,
      );
    }
  }

  void _keys(Canvas canvas) {
    final cy = zoomTop + zoomH / 2;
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

  // Cheap to draw, and its inputs change with every frame of playback.
  @override
  bool shouldRepaint(_LanesPainter old) => true;
}

/// An overlay's bar on the timeline (output clock).
class _Bar {
  const _Bar(this.start, this.end, this.row, this.item, this.selected);

  final double start;
  final double end;
  final int row;
  final OverlayItem item;
  final bool selected;
}

class _CoverTile extends StatelessWidget {
  const _CoverTile({required this.path, required this.onTap});

  final String? path;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final image = path;
    return Semantics(
      label: 'Edit video cover',
      button: true,
      excludeSemantics: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 60,
          height: 72,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Color(0xff29292e)),
              if (image != null)
                Image.file(
                  File(image),
                  fit: BoxFit.cover,
                  cacheWidth: 180,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.black26, Colors.black87],
                  ),
                ),
              ),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const Key('timeline-cover'),
                  onTap: onTap,
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.edit_outlined, size: 21, color: Colors.white),
                      SizedBox(height: 4),
                      Text(
                        'Cover',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
