import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as path;
import 'package:reaction_composer/reaction_composer.dart';
import 'package:uuid/uuid.dart';

import '../../core/edit_history.dart';
import '../../core/export_builder.dart';
import '../../core/layout_math.dart';
import '../../core/models/export_preset.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/reaction_project.dart';
import '../../core/models/take_edit.dart';
import '../../core/providers.dart';
import '../../core/timeline.dart';
import '../common/aspect_selector.dart';
import '../common/format.dart';
import '../export/result_screen.dart';
import '../studio/widgets/reaction_canvas.dart';
import 'editor_timeline.dart';
import 'tool_panels.dart';
import 'zoom_layer.dart';

enum EditorTool { none, layout, zoom, background, audio }

/// Edits a take after recording: a live preview drawn by the export engine, a timeline to
/// split, trim and delete, and tools for the layout, zoom, background and sound. Then exports.
class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({super.key, required this.projectId});

  final String projectId;

  @override
  ConsumerState<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends ConsumerState<EditorScreen> {
  ReactionProject? _project;
  String? _error;
  double _cameraAspect = 9 / 16;

  int? _previewId;
  StreamSubscription<PreviewState>? _previewSub;
  double _position = 0;
  bool _playing = false;
  bool _scrubbing = false;

  EditorTool _tool = EditorTool.none;
  PaneKind _zoomTarget = PaneKind.source;
  int? _selectedClip;
  List<TimelineThumb> _thumbs = const [];

  final _history = UndoStack<EditSnapshot>();
  String? _lastGroup;
  DateTime _lastGroupAt = DateTime(0);

  bool _updating = false;
  ({ExportRequest request, bool rebuild, double position})? _pendingUpdate;

  Timer? _saveDebounce;
  bool _dirty = false;
  late final LibraryNotifier _library;
  late final ReactionComposer _composer;

  bool _exporting = false;
  double _progress = 0;
  String? _jobId;

  @override
  void initState() {
    super.initState();
    _library = ref.read(libraryProvider.notifier);
    _composer = ref.read(composerProvider);
    _init();
  }

  Future<void> _init() async {
    try {
      final library = await ref.read(libraryProvider.future);
      final project = library.project(widget.projectId);
      if (project == null) throw StateError('This reaction was deleted.');
      final paths = ref.read(appPathsProvider);
      final camera = await _composer.probe(paths.abs(project.cameraFile));
      final id = await _composer.createPreview(_previewRequest(project));
      if (!mounted) {
        unawaited(_composer.disposePreview(id));
        return;
      }
      _previewSub = _composer.previewStates(id).listen(_onPreviewState);
      setState(() {
        _project = project;
        _previewId = id;
        if (camera.width > 0 && camera.height > 0) _cameraAspect = camera.width / camera.height;
        if (project.layoutFor(project.aspect).type == LayoutType.cameraOnly) {
          _zoomTarget = PaneKind.camera;
        }
      });
      unawaited(_loadThumbs(project));
    } on PlatformException catch (e) {
      setState(() => _error = e.message ?? 'The preview could not start.');
    } catch (e) {
      setState(() => _error = e is StateError ? e.message : e.toString());
    }
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    final project = _project;
    if (project != null && _dirty) _library.upsertProject(project);
    _previewSub?.cancel();
    final id = _previewId;
    if (id != null) _composer.disposePreview(id);
    super.dispose();
  }

  // MARK: Derived state

  ReactionProject get _p => _project!;
  AspectPreset get _aspect => _p.aspect;
  LayoutSpec get _spec => _p.layoutFor(_aspect);
  List<TakeClip> get _clips => effectiveClips(_p.edit.clips, _p.cameraDuration);
  double get _takePosition => outputToTake(_clips, _position);

  List<Segment> _segmentsFor(ReactionProject p) => p.sourceIsImage
      ? const []
      : buildSegments(
          p.events,
          cameraDuration: p.cameraDuration,
          sourceDuration: p.sourceDuration,
          offset: p.syncOffset,
        );

  ZoomTrack _track(PaneKind kind) => kind == PaneKind.source ? _p.edit.sourceZoom : _p.edit.cameraZoom;

  TakeEdit _withTrack(PaneKind kind, ZoomTrack track) => kind == PaneKind.source
      ? _p.edit.copyWith(sourceZoom: track)
      : _p.edit.copyWith(cameraZoom: track);

  // MARK: Preview

  ExportRequest _previewRequest(ReactionProject p) {
    final paths = ref.read(appPathsProvider);
    return buildExportRequest(
      project: p,
      aspect: p.aspect,
      spec: p.layoutFor(p.aspect),
      sourcePath: paths.abs(p.sourceFile),
      cameraPath: paths.abs(p.cameraFile),
      outputPath: '',
      size: previewSize(p.aspect),
    );
  }

  void _onPreviewState(PreviewState s) {
    if (!mounted) return;
    setState(() {
      _playing = s.playing;
      if (!_scrubbing) _position = s.position;
    });
  }

  /// Sends [next] to the preview. Timing changes reload it at the same moment of the take
  /// (or at [takeTime]); everything else applies at once.
  void _pushPreview(ReactionProject prev, ReactionProject next, {double? takeTime}) {
    final rebuild = prev.aspect != next.aspect ||
        prev.syncOffset != next.syncOffset ||
        !listEquals(prev.edit.clips, next.edit.clips);
    var position = _position;
    if (rebuild) {
      final take = takeTime ?? outputToTake(effectiveClips(prev.edit.clips, prev.cameraDuration), _position);
      final clips = effectiveClips(next.edit.clips, next.cameraDuration);
      position = math.min(takeToOutput(clips, take), math.max(0.0, outputDuration(clips) - 0.01));
      _position = position;
    }
    final pending = _pendingUpdate;
    _pendingUpdate = (
      request: _previewRequest(next),
      rebuild: rebuild || (pending?.rebuild ?? false),
      position: position,
    );
    if (!_updating) _drainUpdates();
  }

  /// One update at a time; while one runs, only the latest waiting one is kept.
  Future<void> _drainUpdates() async {
    final id = _previewId;
    if (id == null) return;
    while (_pendingUpdate != null) {
      final u = _pendingUpdate!;
      _pendingUpdate = null;
      _updating = true;
      try {
        await _composer.updatePreview(id, u.request, rebuild: u.rebuild, position: u.position);
      } on PlatformException catch (e) {
        _snack(e.message ?? 'The preview could not update.');
      } finally {
        _updating = false;
      }
    }
  }

  Future<void> _togglePlay() async {
    final id = _previewId;
    if (id == null) return;
    setState(() => _playing = !_playing);
    if (_playing) {
      await _composer.previewPlay(id);
    } else {
      await _composer.previewPause(id);
    }
  }

  void _onScrub(double t) {
    final id = _previewId;
    if (id == null) return;
    if (_playing) {
      _composer.previewPause(id);
      _playing = false;
    }
    _scrubbing = true;
    setState(() => _position = t);
    _composer.previewSeek(id, t);
  }

  void _seekTo(double t) {
    final id = _previewId;
    if (id == null) return;
    setState(() => _position = t);
    _composer.previewSeek(id, t);
  }

  // MARK: Changes, undo, saving

  void _record() {
    _history.record(EditSnapshot.of(_p));
    _lastGroup = null;
  }

  /// Applies [next] without an undo step (one was recorded when the gesture started).
  void _apply(ReactionProject next, {double? takeTime}) {
    final prev = _p;
    setState(() => _project = next);
    _pushPreview(prev, next, takeTime: takeTime);
    _scheduleSave();
  }

  /// Applies [next] as one undo step. Changes in the same [group] in quick succession (a
  /// drag, a slider) merge into one step.
  void _change(ReactionProject next, {String? group, double? takeTime}) {
    final now = DateTime.now();
    final merge = group != null &&
        group == _lastGroup &&
        now.difference(_lastGroupAt) < const Duration(milliseconds: 800);
    if (!merge) _history.record(EditSnapshot.of(_p));
    _lastGroup = group;
    _lastGroupAt = now;
    _apply(next, takeTime: takeTime);
  }

  void _undo() => _restore(_history.undo(EditSnapshot.of(_p)));

  void _redo() => _restore(_history.redo(EditSnapshot.of(_p)));

  void _restore(EditSnapshot? snapshot) {
    if (snapshot == null) return;
    _lastGroup = null;
    _selectedClip = null;
    _apply(snapshot.applyTo(_p));
  }

  void _scheduleSave() {
    _dirty = true;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 600), () {
      final project = _project;
      if (project == null) return;
      _dirty = false;
      _library.upsertProject(project);
    });
  }

  // MARK: Timeline actions

  void _split() {
    final clips = _clips;
    final next = splitAt(clips, _takePosition);
    if (next.length == clips.length) {
      _snack('Move the playhead away from the ends of a clip to split it.');
      return;
    }
    setState(() => _selectedClip = null);
    _change(_p.copyWith(edit: _p.edit.copyWith(clips: next)));
  }

  void _deleteClip() {
    final i = _selectedClip;
    final clips = _clips;
    if (i == null || i >= clips.length) return;
    if (clips.length <= 1) {
      _snack('The video needs at least one clip. Split it first, then delete a part.');
      return;
    }
    final next = removeClip(clips, i);
    setState(() => _selectedClip = null);
    // Land where the deleted clip was.
    final landing = i < next.length ? next[i].start : next.last.end - 0.05;
    _change(_p.copyWith(edit: _p.edit.copyWith(clips: next)), takeTime: landing);
  }

  void _trimmed(int i, TrimEdge edge, double take) {
    final clips = _clips;
    if (i >= clips.length) return;
    final next = edge == TrimEdge.start
        ? trimStart(clips, i, take)
        : trimEnd(clips, i, take, _p.cameraDuration);
    if (listEquals(next, clips)) return;
    // Show the new first or last frame of the clip.
    final landing = edge == TrimEdge.start ? next[i].start : math.max(next[i].start, next[i].end - 0.05);
    _apply(_p.copyWith(edit: _p.edit.copyWith(clips: next)), takeTime: landing);
  }

  // MARK: Tools

  void _setSpec(LayoutSpec spec, {String? group}) =>
      _change(_p.withLayout(_aspect, spec), group: group);

  void _setAspect(AspectPreset a) => _change(_p.copyWith(aspect: a));

  void _zoomChanged(ZoomValue v) =>
      _apply(_p.copyWith(edit: _withTrack(_zoomTarget, _track(_zoomTarget).withValue(_takePosition, v))));

  void _toggleKeyframe() {
    final track = _track(_zoomTarget);
    final t = _takePosition;
    final next = track.keyAt(t) != null ? track.withoutKeyAt(t) : track.withKeyAt(t);
    _change(_p.copyWith(edit: _withTrack(_zoomTarget, next)));
  }

  void _resetZoom() => _change(_p.copyWith(edit: _withTrack(_zoomTarget, const ZoomTrack())));

  /// Moves the playhead to the previous (-1) or next (+1) keyframe.
  void _jumpToKey(int direction) {
    final keys = _track(_zoomTarget).keys;
    final t = _takePosition;
    final candidates = direction < 0
        ? keys.where((k) => k.t < t - ZoomTrack.sameMoment).map((k) => k.t).toList()
        : keys.where((k) => k.t > t + ZoomTrack.sameMoment).map((k) => k.t).toList();
    if (candidates.isEmpty) return;
    final take = direction < 0 ? candidates.last : candidates.first;
    _seekTo(takeToOutput(_clips, take));
  }

  void _openTool(EditorTool tool) {
    setState(() {
      _tool = tool;
      _selectedClip = null;
      if (tool == EditorTool.zoom && _spec.type == LayoutType.cameraOnly) _zoomTarget = PaneKind.camera;
    });
  }

  // MARK: Thumbnails

  Future<void> _loadThumbs(ReactionProject p) async {
    final duration = p.cameraDuration;
    if (duration <= 0) return;
    final paths = ref.read(appPathsProvider);
    final step = math.max(1.0, duration / 90);
    final times = [for (var t = step / 2; t < duration; t += step) t];
    final dir = path.join(paths.projectDir(p.id), 'thumbs');
    final done = <TimelineThumb>[];
    // In batches, so the strip fills in as frames arrive.
    for (var i = 0; i < times.length; i += 12) {
      final batch = times.sublist(i, math.min(times.length, i + 12));
      try {
        final files = await _composer.thumbnails(paths.abs(p.cameraFile), batch, dir);
        for (var k = 0; k < batch.length && k < files.length; k++) {
          done.add(TimelineThumb(batch[k], files[k]));
        }
      } on PlatformException {
        return; // The timeline works without pictures.
      }
      if (!mounted) return;
      setState(() => _thumbs = List.of(done));
    }
  }

  // MARK: Export

  Future<void> _export() async {
    final project = _p;
    final paths = ref.read(appPathsProvider);
    final id = _previewId;
    if (id != null && _playing) await _composer.previewPause(id);
    final jobId = const Uuid().v4();
    final stamp = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final out = path.join(
      paths.projectDir(project.id),
      'exports',
      '${stamp}_${_aspect.label.replaceAll(':', 'x')}.mp4',
    );
    final request = buildExportRequest(
      project: project,
      aspect: _aspect,
      spec: _spec,
      sourcePath: paths.abs(project.sourceFile),
      cameraPath: paths.abs(project.cameraFile),
      outputPath: out,
    );
    setState(() {
      _exporting = true;
      _progress = 0;
      _jobId = jobId;
    });
    final sub = _composer.progressFor(jobId).listen((v) {
      if (mounted) setState(() => _progress = v);
    });
    try {
      final file = await _composer.exportVideo(jobId, request);
      final record = ExportRecord(file: paths.rel(file), aspect: _aspect, createdAt: DateTime.now());
      final next = _p.copyWith(exports: [record, ..._p.exports]);
      setState(() => _project = next);
      await _library.upsertProject(next);
      if (mounted) {
        unawaited(
          context.push(
            '/player',
            extra: PlayerArgs(path: file, title: '${project.sourceTitle} (${_aspect.label})'),
          ),
        );
      }
    } on PlatformException catch (e) {
      if (e.code != 'cancelled') _snack(e.message ?? 'Export failed.');
    } finally {
      await sub.cancel();
      if (mounted) {
        setState(() {
          _exporting = false;
          _jobId = null;
        });
      }
    }
  }

  Future<void> _showExportSheet() async {
    final go = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => ExportSheet(
        project: _p,
        // The sheet is closed by now, so navigate from the editor.
        onOpen: (record) => context.push(
          '/player',
          extra: PlayerArgs(
            path: ref.read(appPathsProvider).abs(record.file),
            title: '${_p.sourceTitle} (${record.aspect.label})',
          ),
        ),
      ),
    );
    if (go == true) await _export();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // MARK: Build

  @override
  Widget build(BuildContext context) {
    final project = _project;
    return Scaffold(
      appBar: AppBar(
        title: Text(project?.sourceTitle ?? 'Edit', overflow: TextOverflow.ellipsis),
        actions: project == null
            ? null
            : [
                IconButton(
                  tooltip: 'Undo',
                  icon: const Icon(Icons.undo),
                  onPressed: _history.canUndo ? _undo : null,
                ),
                IconButton(
                  tooltip: 'Redo',
                  icon: const Icon(Icons.redo),
                  onPressed: _history.canRedo ? _redo : null,
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8, left: 4),
                  child: FilledButton(
                    onPressed: _exporting ? null : _showExportSheet,
                    child: const Text('Export'),
                  ),
                ),
              ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
          : project == null
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                _body(project),
                if (_exporting)
                  ExportProgressOverlay(
                    progress: _progress,
                    onCancel: () {
                      final id = _jobId;
                      if (id != null) _composer.cancelExport(id);
                    },
                  ),
              ],
            ),
    );
  }

  Widget _body(ReactionProject project) {
    final clips = _clips;
    final duration = outputDuration(clips);
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Center(child: _preview(project)),
            ),
          ),
          Row(
            children: [
              IconButton(
                icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                tooltip: _playing ? 'Pause' : 'Play',
                onPressed: _togglePlay,
              ),
              Text(
                '${formatDuration(_position)} / ${formatDuration(duration)}',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
              const Spacer(),
              AspectPill(value: _aspect, onChanged: _setAspect),
              const SizedBox(width: 12),
            ],
          ),
          EditorTimeline(
            clips: clips,
            pieces: outputPieces(_segmentsFor(project), clips),
            takeDuration: project.cameraDuration,
            position: _position,
            playing: _playing,
            thumbs: _thumbs,
            cameraAspect: _cameraAspect,
            sourceIsImage: project.sourceIsImage,
            sourceKeys: [for (final k in project.edit.sourceZoom.keys) k.t],
            cameraKeys: [for (final k in project.edit.cameraZoom.keys) k.t],
            selectedClip: _selectedClip,
            onScrub: _onScrub,
            onScrubEnd: () => _scrubbing = false,
            onSelectClip: (i) => setState(() {
              _selectedClip = i;
              if (i != null) _tool = EditorTool.none;
            }),
            onTrimStart: _record,
            onTrimEnd: _trimmed,
          ),
          const SizedBox(height: 4),
          _bottom(project),
        ],
      ),
    );
  }

  Widget _preview(ReactionProject project) {
    final spec = _spec;
    final id = _previewId;
    return AspectRatio(
      aspectRatio: _aspect.ratio,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: GestureDetector(
          onTap: _tool == EditorTool.zoom ? null : _togglePlay,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Colors.black),
              if (id != null) Texture(textureId: id, filterQuality: FilterQuality.medium),
              if (_tool == EditorTool.zoom)
                ZoomLayer(
                  panes: computePanes(spec, canvasAspect: _aspect.ratio, sourceAspect: project.sourceAspect),
                  target: _zoomTarget,
                  value: _track(_zoomTarget).valueAt(_takePosition),
                  pictureAspect: _zoomTarget == PaneKind.source ? project.sourceAspect : _cameraAspect,
                  onStart: _record,
                  onChanged: _zoomChanged,
                )
              else
                ReactionCanvas(
                  spec: spec,
                  aspect: _aspect,
                  sourceAspect: project.sourceAspect,
                  background: Colors.transparent,
                  sourceBuilder: (_, _) => const SizedBox.expand(),
                  cameraBuilder: (_, _, _) => const SizedBox.expand(),
                  onSpecChanged: (s) => _setSpec(s, group: 'canvas'),
                  onGestureEnd: () => _lastGroup = null,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottom(ReactionProject project) {
    final spec = _spec;
    switch (_tool) {
      case EditorTool.layout:
        return ToolPanel(
          title: 'Layout',
          onDone: () => _openTool(EditorTool.none),
          child: LayoutPanel(
            spec: spec,
            onChanged: (s, {group}) => _setSpec(s, group: group),
          ),
        );
      case EditorTool.zoom:
        final track = _track(_zoomTarget);
        return ToolPanel(
          title: 'Zoom',
          onDone: () => _openTool(EditorTool.none),
          child: ZoomPanel(
            target: _zoomTarget,
            sourceShown: spec.type != LayoutType.cameraOnly,
            track: track,
            atKey: track.keyAt(_takePosition) != null,
            onTarget: (k) => setState(() => _zoomTarget = k),
            onToggleKey: _toggleKeyframe,
            onReset: track.isEmpty ? null : _resetZoom,
            onPrevKey: () => _jumpToKey(-1),
            onNextKey: () => _jumpToKey(1),
          ),
        );
      case EditorTool.background:
        return ToolPanel(
          title: 'Background',
          onDone: () => _openTool(EditorTool.none),
          child: BackgroundPanel(
            background: project.edit.background,
            spacing: spec.spacing,
            onBackground: (b) => _change(_p.copyWith(edit: _p.edit.copyWith(background: b))),
            onSpacing: (v) => _setSpec(spec.copyWith(spacing: v), group: 'spacing'),
          ),
        );
      case EditorTool.audio:
        return ToolPanel(
          title: 'Audio',
          onDone: () => _openTool(EditorTool.none),
          child: AudioPanel(
            project: project,
            onSourceVolume: (v) => _change(_p.copyWith(sourceVolume: v), group: 'sourceVolume'),
            onMicVolume: (v) => _change(_p.copyWith(micVolume: v), group: 'micVolume'),
            onSync: (v) => _change(_p.copyWith(syncOffset: v), group: 'sync'),
          ),
        );
      case EditorTool.none:
        final selected = _selectedClip;
        return ToolBar(
          items: selected != null
              ? [
                  ToolItem(Icons.content_cut, 'Split', _split),
                  ToolItem(Icons.delete_outline, 'Delete', _deleteClip),
                  ToolItem(Icons.check, 'Done', () => setState(() => _selectedClip = null)),
                ]
              : [
                  ToolItem(Icons.content_cut, 'Split', _split),
                  ToolItem(Icons.dashboard_outlined, 'Layout', () => _openTool(EditorTool.layout)),
                  ToolItem(Icons.zoom_in, 'Zoom', () => _openTool(EditorTool.zoom)),
                  ToolItem(Icons.format_color_fill, 'Background', () => _openTool(EditorTool.background)),
                  ToolItem(Icons.graphic_eq, 'Audio', () => _openTool(EditorTool.audio)),
                ],
        );
    }
  }
}
