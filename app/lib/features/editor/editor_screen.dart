import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as path;
import 'package:reaction_composer/reaction_composer.dart';
import 'package:uuid/uuid.dart';

import '../../core/ai/ai_errors.dart';
import '../../core/ai/fal_client.dart';
import '../../core/ai/ai_providers.dart';
import '../../core/ai/ai_services.dart';
import '../../core/auto_cut.dart';
import '../../core/features.dart';
import '../../core/edit_history.dart';
import '../../core/export_builder.dart';
import '../../core/highlights.dart';
import '../../core/layout_math.dart';
import '../../core/models/audio_items.dart';
import '../../core/models/effects.dart';
import '../../core/models/export_preset.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/overlays.dart';
import '../../core/models/reaction_project.dart';
import '../../core/models/take_edit.dart';
import '../../core/providers.dart';
import '../../core/services/media_import.dart';
import '../../core/source_timing.dart';
import '../../core/models/whistles.dart';
import '../../core/timeline.dart';
import '../common/aspect_selector.dart';
import '../common/format.dart';
import '../export/result_screen.dart';
import '../studio/widgets/reaction_canvas.dart';
import 'cover_editor.dart';
import 'editor_timeline.dart';
import 'overlay_layer.dart';
import 'review_sheet.dart';
import 'sound_tools.dart';
import 'source_stems.dart';
import 'whistle_sheet.dart';
import 'tool_panels.dart';
import 'zoom_layer.dart';

enum EditorTool {
  none,
  layout,
  zoom,
  background,
  audio,
  captions,
  adjust,
  overlay,
  video,
  autoCut,
  sound,
  effects,
  effect,
  clipper,
}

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
  PaneKind _adjustTarget = PaneKind.source;
  int? _selectedClip;
  String? _selectedOverlay;
  String? _selectedSound;
  String? _selectedEffect;
  AutoCutOptions _autoCut = const AutoCutOptions();

  // A voice-over being recorded: where it started (output clock) and when.
  bool _recordingVoice = false;
  String? _voiceFile;
  double _voiceStart = 0;
  DateTime _voiceStartedAt = DateTime(0);
  Timer? _voiceTicker;

  /// Take time inside the selected stretch of the video's strip.
  double? _videoSelection;
  bool _transcribing = false;
  bool _analyzing = false;
  /// HeyGen avatar videos being made in the background.
  int _avatarJobs = 0;
  double _clipLength = 30;
  bool _clipping = false;
  List<Highlight>? _highlights;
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
      final saved = library.project(widget.projectId);
      if (saved == null) throw StateError('This reaction was deleted.');
      final paths = ref.read(appPathsProvider);
      final stems = saved.edit.stems;
      final missing = stems != null && stems.files.any((file) => !File(paths.abs(file)).existsSync());
      // Let the project open for repair, without bringing back muted music.
      var project = missing
          ? saved.copyWith(edit: saved.edit.copyWith(clearStems: true), sourceVolume: stems.enabled ? 0 : saved.sourceVolume)
          : saved;
      final track = project.edit.whistles;
      if (track != null && track.enhanced != null && !File(paths.abs(track.enhanced!)).existsSync()) {
        project = project.copyWith(edit: project.edit.copyWith(whistles: track.withFile(null)));
      }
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
          _adjustTarget = PaneKind.camera;
        }
      });
      if (missing) _snack('Separated audio is missing. Check the Video volume and import the tracks again in Audio.');
      unawaited(_loadThumbs(project));
    } on PlatformException catch (e) {
      setState(() => _error = e.message ?? 'The preview could not start.');
    } catch (e) {
      setState(() => _error = e is StateError ? e.message : e.toString());
    }
  }

  @override
  void dispose() {
    _voiceTicker?.cancel();
    if (_recordingVoice) unawaited(_composer.stopVoiceRecording());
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

  List<Segment> _segmentsFor(ReactionProject p) => sourceSegments(p);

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
      resolve: paths.abs,
    );
  }

  /// Added sounds are composition tracks: moving one, or changing its file, needs a reload
  /// (volume, fades and ducking don't).
  static String _soundTiming(ReactionProject p) {
    final clips = effectiveClips(p.edit.clips, p.cameraDuration);
    return [
      for (final a in p.edit.audio)
        '${a.file}:${audioPieces(a, clips).map((x) => '${x.at},${x.from},${x.duration}').join('/')}',
      'voice=${p.edit.voiceFile}',
      if (p.edit.stems?.enabled == true) 'stems=${p.edit.stems!.files.join("|")}',
    ].join(';');
  }

  /// Video overlays become composition tracks, so changing one needs a reload.
  static String _videoOverlays(ReactionProject p) => [
    for (final o in p.edit.overlays)
      if (o.type == OverlayType.video) '${o.id}|${o.file}|${o.start}|${o.end}',
  ].join(';');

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
        !listEquals(prev.edit.clips, next.edit.clips) ||
        !listEquals(prev.edit.sourceTiming, next.edit.sourceTiming) ||
        _videoOverlays(prev) != _videoOverlays(next) ||
        _soundTiming(prev) != _soundTiming(next);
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
    final next = snapshot.applyTo(_p);
    if (next.edit.overlay(_selectedOverlay) == null) {
      _selectedOverlay = null;
      if (_tool == EditorTool.overlay) _tool = EditorTool.none;
    }
    if (next.edit.sound(_selectedSound) == null) {
      _selectedSound = null;
      if (_tool == EditorTool.sound) _tool = EditorTool.none;
    }
    if (next.edit.effect(_selectedEffect) == null) {
      _selectedEffect = null;
      if (_tool == EditorTool.effect) _tool = EditorTool.none;
    }
    _apply(next);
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
      _videoSelection = null;
      if (tool != EditorTool.overlay) _selectedOverlay = null;
      if (tool != EditorTool.sound) _selectedSound = null;
      if (tool != EditorTool.effect) _selectedEffect = null;
      if (_spec.type == LayoutType.cameraOnly) {
        _zoomTarget = PaneKind.camera;
        _adjustTarget = PaneKind.camera;
      }
    });
  }

  // MARK: Overlays

  void _selectOverlay(String? id) {
    setState(() {
      _selectedOverlay = id;
      _selectedSound = null;
      _selectedClip = null;
      _videoSelection = null;
      _tool = id == null ? EditorTool.none : EditorTool.overlay;
    });
    // Show the overlay being edited.
    final item = _p.edit.overlay(id);
    if (item != null && !item.visibleAt(_takePosition)) {
      _seekTo(takeToOutput(_clips, math.min(item.start + 0.05, item.end)));
    }
  }

  void _setOverlay(OverlayItem item, {String? group}) =>
      _change(_p.copyWith(edit: _p.edit.withOverlay(item)), group: group);

  /// Where a new overlay starts and ends (take clock): from the playhead for [length] seconds
  /// of the finished video, moved earlier when the playhead is near the end.
  (double, double) _newOverlayTimes(double length) {
    final clips = _clips;
    final total = outputDuration(clips);
    var start = _position;
    if (total - start < math.min(length, 1)) start = math.max(0, total - length);
    final end = math.min(total, start + length);
    return (outputToTake(clips, start), end >= total ? clips.last.end : outputToTake(clips, end));
  }

  void _addOverlay(OverlayItem item) {
    _change(_p.copyWith(edit: _p.edit.copyWith(overlays: [..._p.edit.overlays, item])));
    _selectOverlay(item.id);
  }

  Future<void> _addText() async {
    final text = await askText(context, title: 'Add text');
    if (text == null || text.trim().isEmpty || !mounted) return;
    final (start, end) = _newOverlayTimes(3);
    _addOverlay(
      OverlayItem(
        id: const Uuid().v4(),
        type: OverlayType.text,
        start: start,
        end: end,
        cy: 0.3,
        text: text.trim(),
      ),
    );
  }

  Future<void> _editText(OverlayItem item) async {
    final text = await askText(context, title: 'Edit text', initial: item.text);
    if (text == null || text.trim().isEmpty || !mounted) return;
    _setOverlay(item.copyWith(text: text.trim()));
  }

  /// A picture or video from Photos, copied into the project.
  Future<void> _addMedia() async {
    final picked = await ImagePicker().pickMedia();
    if (picked == null || !mounted) return;
    final paths = ref.read(appPathsProvider);
    final id = const Uuid().v4();
    final dir = path.join(paths.projectDir(_p.id), 'overlays');
    await Directory(dir).create(recursive: true);
    final isImage = MediaImporter.isImagePath(picked.path);
    try {
      if (isImage) {
        // PNGs keep their transparency; other formats become an upright JPEG.
        final png = path.extension(picked.path).toLowerCase() == '.png';
        final out = path.join(dir, '$id${png ? '.png' : '.jpg'}');
        double aspect;
        if (png) {
          await File(picked.path).copy(out);
          final image = await decodeImageFromList(await File(out).readAsBytes());
          aspect = image.width / image.height;
          image.dispose();
        } else {
          final info = await _composer.importImage(picked.path, out, maxSide: 2048);
          aspect = info.width / math.max(1, info.height);
        }
        final (start, end) = _newOverlayTimes(4);
        _addOverlay(
          OverlayItem(
            id: id,
            type: OverlayType.image,
            start: start,
            end: end,
            size: 0.4,
            file: paths.rel(out),
            mediaAspect: aspect,
          ),
        );
      } else {
        final out = path.join(dir, '$id${path.extension(picked.path).toLowerCase()}');
        await File(picked.path).copy(out);
        final info = await _composer.probe(out);
        if (info.width <= 0 || info.durationSec <= 0) throw const FormatException('That video has no picture.');
        final (start, end) = _newOverlayTimes(info.durationSec);
        _addOverlay(
          OverlayItem(
            id: id,
            type: OverlayType.video,
            start: start,
            end: end,
            size: 0.45,
            file: paths.rel(out),
            mediaAspect: info.width / info.height,
          ),
        );
      }
    } on PlatformException catch (e) {
      _snack(e.message ?? 'That file could not be added.');
    } on Exception catch (e) {
      _snack(e is FormatException ? e.message : 'That file could not be added.');
    }
  }

  // MARK: AI pictures and video (fal.ai)

  /// Media: from Photos, or made by fal.ai.
  Future<void> _openMedia() async {
    final keys = await ref.read(aiKeysProvider.future);
    final hasFal = keys.containsKey(AiService.fal);
    final hasHeyGen = keys.containsKey(AiService.heyGen);
    final features = ref.read(featureFlagsProvider);
    if (!mounted) return;
    Widget key() => const Tooltip(message: 'Needs a fal.ai key', child: Icon(Icons.key_outlined, size: 18));
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('From Photos'),
              subtitle: const Text('A picture or video on this iPhone', style: TextStyle(fontSize: 12)),
              onTap: () => Navigator.pop(context, 'photos'),
            ),
            if (features.usesAi(AiService.fal))
              ListTile(
                leading: const Icon(Icons.auto_awesome_outlined),
                title: const Text('AI picture'),
                subtitle: const Text('Describe it and fal.ai draws it', style: TextStyle(fontSize: 12)),
                trailing: hasFal ? null : key(),
                onTap: () => Navigator.pop(context, 'picture'),
              ),
            if (features.usesAi(AiService.heyGen))
              ListTile(
                leading: const Icon(Icons.face_retouching_natural_outlined),
                title: const Text('AI avatar'),
                subtitle: const Text('A presenter that says your script (HeyGen)', style: TextStyle(fontSize: 12)),
                trailing: hasHeyGen ? null : key(),
                onTap: () => Navigator.pop(context, 'avatar'),
              ),
            if (features.usesAi(AiService.fal))
              ListTile(
                leading: const Icon(Icons.movie_creation_outlined),
                title: const Text('AI video'),
                subtitle: const Text('A short clip from words, or from this frame', style: TextStyle(fontSize: 12)),
                trailing: hasFal ? null : key(),
                onTap: () => Navigator.pop(context, 'video'),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    try {
      switch (choice) {
        case 'photos':
          await _addMedia();
        case 'picture':
          await _aiPicture();
        case 'video':
          await _aiVideo();
        case 'avatar':
          await _aiAvatar();
      }
    } on AiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? 'That could not be added.');
    }
  }

  String get _overlaysDir => path.join(ref.read(appPathsProvider).projectDir(_p.id), 'overlays');

  Future<double> _pictureAspect(String file) async {
    final image = await decodeImageFromList(await File(file).readAsBytes());
    final aspect = image.width / math.max(1, image.height);
    image.dispose();
    return aspect;
  }

  Future<void> _aiPicture() async {
    final key = await keyFor(context, ref, AiService.fal, 'AI picture');
    if (key == null || !mounted) return;
    final req = await showModalBottomSheet<PromptResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const PromptSheet(
        title: 'AI picture',
        hint: 'Describe the picture',
        suggestions: [
          'A shocked cartoon face, sticker style',
          'Neon "WOW" sign',
          'A big red arrow pointing right',
          'Cozy studio background',
        ],
        choices: ['Square', 'Frame shape'],
        note: 'A few cents per picture on your fal.ai account.',
      ),
    );
    if (req == null || !mounted) return;
    final id = const Uuid().v4();
    final out = path.join(_overlaysDir, '$id.png');
    final square = req.choice == 'Square';
    final fal = ref.read(falProvider);
    await withBusy(
      context,
      'Drawing it…',
      () => fal.image(key, prompt: req.prompt, aspect: square ? 1.0 : _aspect.ratio, outPath: out),
    );
    if (!mounted) return;
    final aspect = await _pictureAspect(out);
    final (start, end) = _newOverlayTimes(4);
    _addOverlay(
      OverlayItem(
        id: id,
        type: OverlayType.image,
        start: start,
        end: end,
        size: square ? 0.45 : 1.0,
        file: ref.read(appPathsProvider).rel(out),
        mediaAspect: aspect,
      ),
    );
  }

  Future<void> _aiVideo() async {
    final key = await keyFor(context, ref, AiService.fal, 'AI video');
    if (key == null || !mounted) return;
    const perSecond = FalClient.videoDollarsPerSecond;
    final req = await showModalBottomSheet<PromptResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => PromptSheet(
        title: 'AI video',
        hint: 'Describe what happens',
        suggestions: const [
          'Confetti bursts across the screen',
          'Slow push-in, dramatic lighting',
          'The scene explodes into colour',
        ],
        choices: const ['From words only', 'Start from this frame'],
        lengths: const [4, 6, 8, 10],
        initialLength: 4,
        costFor: (s) =>
            'About \$${((s ?? 4) * perSecond).toStringAsFixed(2)} on your fal.ai account. Takes a minute or two.',
      ),
    );
    if (req == null || !mounted) return;
    final dir = _overlaysDir;
    await Directory(dir).create(recursive: true);
    final id = const Uuid().v4();
    final out = path.join(dir, '$id.mp4');
    String? frame;
    if (req.choice == 'Start from this frame') {
      frame = path.join(dir, '$id-start.jpg');
      final paths = ref.read(appPathsProvider);
      final request = buildExportRequest(
        project: _p,
        aspect: _aspect,
        spec: _spec,
        sourcePath: paths.abs(_p.sourceFile),
        cameraPath: paths.abs(_p.cameraFile),
        outputPath: '',
        size: previewSize(_aspect),
        resolve: paths.abs,
      );
      await _composer.renderFrame(request, _position, frame);
    }
    if (!mounted) return;
    final fal = ref.read(falProvider);
    final seconds = (req.seconds ?? 4).round();
    await withBusy(
      context,
      'Making the video… this takes a minute or two.',
      () => fal.video(key, prompt: req.prompt, aspect: _aspect.ratio, seconds: seconds, fromImage: frame, outPath: out),
    );
    if (frame != null) {
      final f = File(frame);
      unawaited(f.delete().catchError((_) => f));
    }
    if (!mounted) return;
    final info = await _composer.probe(out);
    final (start, end) = _newOverlayTimes(info.durationSec);
    _addOverlay(
      OverlayItem(
        id: id,
        type: OverlayType.video,
        start: start,
        end: end,
        size: 0.6,
        file: ref.read(appPathsProvider).rel(out),
        mediaAspect: info.width / math.max(1, info.height),
      ),
    );
  }

  /// Starts a HeyGen avatar video; it's added to the timeline when it's ready, while you keep
  /// editing.
  Future<void> _aiAvatar() async {
    final key = await keyFor(context, ref, AiService.heyGen, 'AI avatar');
    if (key == null || !mounted) return;
    final req = await showModalBottomSheet<(String, String)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => AvatarSheet(apiKey: key),
    );
    if (req == null || !mounted) return;
    final dir = _overlaysDir;
    await Directory(dir).create(recursive: true);
    final id = const Uuid().v4();
    final out = path.join(dir, '$id.mp4');
    final (start, _) = _newOverlayTimes(1);
    final aspect = _aspect.ratio;
    final heygen = ref.read(heyGenProvider);
    setState(() => _avatarJobs++);
    _snack('HeyGen is making your avatar video. It appears on the timeline in a few minutes.');
    try {
      await heygen.avatarVideo(key, avatarId: req.$1, script: req.$2, aspect: aspect, outPath: out);
      if (!mounted) return;
      final info = await _composer.probe(out);
      final clips = _clips;
      _addOverlay(
        OverlayItem(
          id: id,
          type: OverlayType.video,
          start: start,
          end: math.min(start + info.durationSec, clips.last.end),
          cx: 0.75,
          cy: 0.7,
          size: 0.45,
          file: ref.read(appPathsProvider).rel(out),
          mediaAspect: info.width / math.max(1, info.height),
        ),
      );
      _snack('Your avatar video is on the timeline.');
    } on AiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? "The avatar video couldn't be added.");
    } finally {
      if (mounted) setState(() => _avatarJobs--);
    }
  }

  /// A picture overlay changed by fal.ai: [work] gets a copy of it and writes the new picture to
  /// the path it's given. One undo step. [fullSize]: send the picture as it is, not a 1024 px copy.
  Future<void> _aiOnPicture(
    OverlayItem item,
    String feature,
    String busy,
    Future<void> Function(String key, String input, String out) work, {
    bool fullSize = false,
  }) async {
    final key = await keyFor(context, ref, AiService.fal, feature);
    if (key == null || !mounted) return;
    final paths = ref.read(appPathsProvider);
    final id = const Uuid().v4();
    final small = File(path.join(_overlaysDir, '$id-in.jpg'));
    final out = path.join(_overlaysDir, '$id.png');
    try {
      // fal takes pictures inline, which suits small files.
      final input = fullSize ? paths.abs(item.file) : small.path;
      if (!fullSize) await _composer.importImage(paths.abs(item.file), small.path, maxSide: 1024);
      if (!mounted) return;
      await withBusy(context, busy, () => work(key, input, out));
      if (!mounted) return;
      final aspect = await _pictureAspect(out);
      _setOverlay(item.copyWith(file: paths.rel(out), mediaAspect: aspect));
    } on AiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? 'That picture could not be changed.');
    } finally {
      if (small.existsSync()) unawaited(small.delete().catchError((_) => small));
    }
  }

  Future<void> _aiEditPicture(OverlayItem item) async {
    final req = await showModalBottomSheet<PromptResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const PromptSheet(
        title: 'Edit with words',
        hint: 'What should change?',
        suggestions: ['Turn it into a cartoon', 'Add sunglasses', 'Make it night time', 'Plain white background'],
        note: 'About 4 cents on your fal.ai account.',
      ),
    );
    if (req == null || !mounted) return;
    final fal = ref.read(falProvider);
    await _aiOnPicture(
      item,
      'Edit with words',
      'Changing the picture…',
      (key, input, out) => fal.edit(key, inPath: input, prompt: req.prompt, outPath: out),
    );
  }

  Future<void> _aiExpandPicture(OverlayItem item) async {
    final ratio = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Expand to', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'fal.ai paints in the new parts to match.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  for (final r in const ['9:16', '4:5', '1:1', '16:9'])
                    ActionChip(label: Text(r), onPressed: () => Navigator.pop(context, r)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (ratio == null || !mounted) return;
    final fal = ref.read(falProvider);
    await _aiOnPicture(
      item,
      'Expand',
      'Expanding the picture…',
      (key, input, out) => fal.expand(key, inPath: input, ratio: ratio, outPath: out),
    );
  }

  Future<void> _aiUpscalePicture(OverlayItem item) async {
    final fal = ref.read(falProvider);
    await _aiOnPicture(
      item,
      'Upscale',
      'Making it sharper…',
      (key, input, out) => fal.upscale(key, inPath: input, outPath: out),
      fullSize: true,
    );
  }

  void _deleteOverlay(String id) {
    _change(_p.copyWith(edit: _p.edit.copyWith(overlays: [for (final o in _p.edit.overlays) if (o.id != id) o])));
    _selectOverlay(null);
  }

  void _overlayStartHere(OverlayItem item) {
    final t = _takePosition;
    if (t >= item.end - 0.1) {
      _snack('Move the playhead before where it ends.');
      return;
    }
    _setOverlay(item.copyWith(start: t));
  }

  void _overlayEndHere(OverlayItem item) {
    final t = _takePosition;
    if (t <= item.start + 0.1) {
      _snack('Move the playhead after where it starts.');
      return;
    }
    _setOverlay(item.copyWith(end: t));
  }

  // MARK: Video timing

  void _selectVideo(double outputTime) {
    if (!_p.hasSourceVideo) return;
    _seekTo(outputTime);
    setState(() {
      _videoSelection = outputToTake(_clips, outputTime);
      _selectedClip = null;
      _selectedOverlay = null;
      _tool = EditorTool.none;
    });
  }

  /// Index in the base timing of the selected stretch (base = before the sync offset).
  int get _selectedPiece => pieceAt(baseTiming(_p), (_videoSelection ?? 0) - _p.syncOffset);

  /// Applies an edit to the video's timing as one undo step. [unchanged] explains a no-op.
  void _editTiming(List<Segment> Function(List<Segment> base) edit, {String? unchanged, String? group}) {
    List<Segment> tidy(List<Segment> s) => normalizeTiming(
      s,
      takeDuration: _p.cameraDuration,
      sourceDuration: _p.sourceDuration,
      holdAtEnd: false,
    );
    final base = baseTiming(_p);
    final next = tidy(edit(base));
    if (listEquals(next, tidy(base))) {
      if (unchanged != null) _snack(unchanged);
      return;
    }
    _change(_p.copyWith(edit: _p.edit.withSourceTiming(next)), group: group);
  }

  void _splitVideo() {
    final t = _takePosition - _p.syncOffset;
    _editTiming(
      (b) => splitTiming(b, t),
      unchanged: 'Move the playhead inside the stretch, away from its ends.',
    );
    setState(() => _videoSelection = _takePosition + 0.01);
  }

  void _togglePause() {
    final i = _selectedPiece;
    _editTiming((b) => setPaused(b, i, !b[i].freeze));
  }

  void _skipVideo() {
    final i = _selectedPiece;
    _editTiming((b) => skipPiece(b, i), unchanged: 'A paused stretch has nothing to skip.');
  }

  Future<void> _chooseSpeed() async {
    final i = _selectedPiece;
    final current = baseTiming(_p)[i].speed;
    final speed = await showModalBottomSheet<double>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Video speed', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Plays this stretch faster or slower; voices keep their pitch.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final v in kVideoSpeeds)
                    ChoiceChip(
                      label: Text('${_speedLabel(v)}×'),
                      selected: v == current,
                      onSelected: (_) => Navigator.of(context).pop(v),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (speed == null || !mounted) return;
    _editTiming((b) => setSpeed(b, i, speed));
  }

  static String _speedLabel(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  void _endVideoHere() {
    final t = _takePosition - _p.syncOffset;
    _editTiming((b) => endVideoAt(b, t), unchanged: 'The video already holds still from here.');
  }

  /// Outline for the selected stretch on the video's strip.
  List<(double, double)> _videoHighlights(ReactionProject project, List<TakeClip> clips) {
    final t = _videoSelection;
    if (t == null || !project.hasSourceVideo) return const [];
    final segments = sourceSegments(project);
    if (segments.isEmpty) return const [];
    return [
      for (final piece in outputPieces([segments[pieceAt(segments, t)]], clips)) (piece.start, piece.end),
    ];
  }

  // MARK: Captions

  /// Finds the words you say and their times. [showCaptions]: turn captions on as well
  /// (AutoCut and ducking only need the times).
  Future<void> _transcribe({bool showCaptions = true}) async {
    setState(() => _transcribing = true);
    try {
      final paths = ref.read(appPathsProvider);
      final words = [
        for (final w in await _composer.transcribe(paths.abs(_p.cameraFile)))
          CaptionWord(w.text, w.start, w.end),
      ];
      if (!mounted) return;
      if (words.isEmpty) {
        _snack('No speech was heard in this take.');
        return;
      }
      final captions = _p.edit.captions.copyWith(
        words: words,
        cues: buildCues(words),
        show: showCaptions || (_p.edit.captions.show && _p.edit.captions.hasTranscript),
      );
      _change(_p.copyWith(edit: _p.edit.copyWith(captions: captions)));
    } on PlatformException catch (e) {
      _snack(e.message ?? 'Transcription failed.');
    } finally {
      if (mounted) setState(() => _transcribing = false);
    }
  }

  void _setCaptions(Captions captions, {String? group}) =>
      _change(_p.copyWith(edit: _p.edit.copyWith(captions: captions)), group: group);

  Future<void> _editCaptions() async {
    final cues = await showModalBottomSheet<List<CaptionCue>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.8,
        child: CaptionEditor(cues: _p.edit.captions.cues),
      ),
    );
    if (cues == null || !mounted) return;
    _setCaptions(_p.edit.captions.copyWith(cues: cues));
  }

  // MARK: AutoCut

  AutoCutResult? _autoCutResult(ReactionProject p) {
    final words = p.edit.captions.words;
    if (words.isEmpty) return null;
    return autoCut(words, p.edit.clips, p.cameraDuration, _autoCut);
  }

  void _applyAutoCut() {
    final r = _autoCutResult(_p);
    if (r == null || !r.changes) return;
    _change(_p.copyWith(edit: _p.edit.copyWith(clips: r.clips)), takeTime: r.clips.first.start);
    setState(() {
      _tool = EditorTool.none;
      _selectedClip = null;
    });
    _snack('Cut ${formatDuration(r.secondsSaved)} of pauses and slips. Undo brings them back.');
  }

  // MARK: Sounds

  String get _soundsDir => path.join(ref.read(appPathsProvider).projectDir(_p.id), 'sounds');

  String _newSoundPath(String ext) => path.join(_soundsDir, '${const Uuid().v4()}$ext');

  /// Adds a sound file at the playhead (take clock for effects, else the finished video's).
  Future<void> _addSoundFile(String file, AudioKind kind, String name, {double? duration}) async {
    final length = duration ?? await _composer.audioDuration(file);
    if (!mounted) return;
    final clips = _clips;
    final total = outputDuration(clips);
    final music = kind == AudioKind.music;
    // At the playhead, moved earlier when the playhead is near the end so the sound is heard.
    // Music starts from the top then, filling the video.
    var at = _position;
    if (music && total - at < 3) at = 0;
    if (!music && total - at < math.min(length, 1)) at = math.max(0, total - length);
    final start = kind == AudioKind.effect ? outputToTake(clips, at) : at;
    // Music fills the rest of the video, looping; other sounds play once.
    final playFor = music ? math.max(AudioItem.minDuration, total - at) : length;
    final item = AudioItem.added(
      id: const Uuid().v4(),
      kind: kind,
      file: ref.read(appPathsProvider).rel(file),
      name: name,
      start: start,
      fileDuration: length,
      duration: playFor,
    );
    _change(_p.copyWith(edit: _p.edit.copyWith(audio: [..._p.edit.audio, item])));
    _selectSound(item.id);
  }

  void _selectSound(String? id) {
    setState(() {
      _selectedSound = id;
      _selectedOverlay = null;
      _selectedClip = null;
      _videoSelection = null;
      _tool = id == null ? EditorTool.none : EditorTool.sound;
    });
  }

  void _setSound(AudioItem item, {String? group}) =>
      _change(_p.copyWith(edit: _p.edit.withSound(item)), group: group);

  void _deleteSound(String id) {
    _change(_p.copyWith(edit: _p.edit.copyWith(audio: [for (final a in _p.edit.audio) if (a.id != id) a])));
    _selectSound(null);
  }

  /// The playhead on the sound's own clock.
  double _soundClock(AudioItem item) => item.followsCuts ? _takePosition : _position;

  void _soundStartHere(AudioItem item) {
    final t = _soundClock(item);
    // Keeps its end where it was when it can; otherwise moves the whole sound.
    final end = item.end;
    if (end - t >= AudioItem.minDuration && t >= item.start) {
      final cut = t - item.start;
      final into = item.trimStart + cut;
      _setSound(item.copyWith(start: t, duration: end - t, trimStart: item.loop ? into % item.fileDuration : into));
    } else {
      _setSound(item.copyWith(start: t));
    }
  }

  void _soundEndHere(AudioItem item) {
    final t = _soundClock(item);
    if (t - item.start < AudioItem.minDuration) {
      _snack('Move the playhead after where it starts.');
      return;
    }
    final longest = item.loop ? double.infinity : item.available;
    _setSound(item.copyWith(duration: math.min(t - item.start, longest)));
  }

  Future<void> _openSounds() async {
    final action = await showModalBottomSheet<SoundAction>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const FractionallySizedBox(heightFactor: 0.75, child: SoundMenu()),
    );
    if (action == null || !mounted) return;
    try {
      switch (action) {
        case SoundAction.effects:
          await _addFromLibrary(AudioKind.effect);
        case SoundAction.music:
          await _addFromLibrary(AudioKind.music);
        case SoundAction.record:
          await _startVoiceover();
        case SoundAction.fromVideo:
          await _soundFromVideo();
        case SoundAction.fromFiles:
          await _soundFromFiles();
        case SoundAction.speech:
          await _addSpeech();
        case SoundAction.naturalVoice:
          await _addNaturalVoice();
        case SoundAction.generateEffect:
          await _generateEffect();
        case SoundAction.generateMusic:
          await _generateMusic();
      }
    } on PlatformException catch (e) {
      _snack(e.message ?? 'That sound could not be added.');
    } on AiException catch (e) {
      _snack(e.message);
    } on FileSystemException {
      _snack('That sound could not be saved.');
    }
  }

  Future<void> _addFromLibrary(AudioKind kind) async {
    final pick = await showModalBottomSheet<LibrarySound>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => FractionallySizedBox(heightFactor: 0.7, child: LibraryPicker(kind: kind)),
    );
    if (pick == null || !mounted) return;
    // App sounds are copied into the project once, so the engine can read them as files.
    final out = path.join(_soundsDir, pick.asset);
    if (!File(out).existsSync()) {
      final data = await rootBundle.load(pick.assetPath);
      await Directory(_soundsDir).create(recursive: true);
      await File(out).writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    }
    await _addSoundFile(out, kind, pick.name);
  }

  Future<void> _soundFromVideo() async {
    final picked = await ImagePicker().pickVideo(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    final out = _newSoundPath('.m4a');
    final length = await withBusy(context, 'Taking out the sound…', () => _composer.extractAudio(picked.path, out));
    if (length == null || !mounted) return;
    await _addSoundFile(out, AudioKind.extracted, path.basenameWithoutExtension(picked.name), duration: length);
  }

  Future<void> _soundFromFiles() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Audio', uniformTypeIdentifiers: ['public.audio']),
      ],
    );
    if (file == null || !mounted) return;
    await Directory(_soundsDir).create(recursive: true);
    final out = _newSoundPath(path.extension(file.name).toLowerCase());
    await File(out).writeAsBytes(await file.readAsBytes(), flush: true);
    await _addSoundFile(out, AudioKind.music, path.basenameWithoutExtension(file.name));
  }

  Future<void> _addSpeech() async {
    final voices = await _composer.speechVoices();
    if (!mounted) return;
    final req = await showModalBottomSheet<(String, String?, double)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SpeechSheet(voices: voices),
    );
    if (req == null || !mounted) return;
    final out = _newSoundPath('.caf');
    final length = await withBusy(
      context,
      'Speaking…',
      () => _composer.speak(req.$1, out, voiceId: req.$2, rate: req.$3),
    );
    if (length == null || !mounted) return;
    await _addSoundFile(out, AudioKind.speech, _shortName(req.$1), duration: length);
  }

  static String _shortName(String text) => text.length <= 24 ? text : '${text.substring(0, 23)}…';

  Future<void> _addNaturalVoice() async {
    final key = await keyFor(context, ref, AiService.elevenLabs, 'Natural voice');
    if (key == null || !mounted) return;
    final req = await showModalBottomSheet<(String, String, String)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => NaturalVoiceSheet(apiKey: key),
    );
    if (req == null || !mounted) return;
    final out = _newSoundPath('.mp3');
    final client = ref.read(elevenLabsProvider);
    await withBusy(context, 'Making the voice…', () => client.speak(key, voiceId: req.$2, text: req.$1, outPath: out));
    if (!mounted) return;
    await _addSoundFile(out, AudioKind.speech, '${req.$3}: ${_shortName(req.$1)}');
  }

  Future<void> _generateEffect() async {
    final key = await keyFor(context, ref, AiService.elevenLabs, 'Sound effect from words');
    if (key == null || !mounted) return;
    final req = await showModalBottomSheet<PromptResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const PromptSheet(
        title: 'Sound effect from words',
        hint: 'Describe the sound',
        suggestions: ['Crowd gasps', 'Studio audience laughing', 'Record scratch', 'Applause', 'Dramatic drum hit'],
        lengths: [null, 1, 2, 4, 8],
        initialLength: null,
      ),
    );
    if (req == null || !mounted) return;
    final out = _newSoundPath('.mp3');
    final client = ref.read(elevenLabsProvider);
    await withBusy(
      context,
      'Making the sound…',
      () => client.soundEffect(key, prompt: req.prompt, seconds: req.seconds, outPath: out),
    );
    if (!mounted) return;
    await _addSoundFile(out, AudioKind.effect, _shortName(req.prompt));
  }

  Future<void> _generateMusic() async {
    final key = await keyFor(context, ref, AiService.elevenLabs, 'Music from words');
    if (key == null || !mounted) return;
    final remaining = outputDuration(_clips) - _position;
    final fit = remaining.clamp(10.0, 300.0).roundToDouble();
    final req = await showModalBottomSheet<PromptResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => PromptSheet(
        title: 'Music from words',
        hint: 'Describe the music',
        suggestions: const [
          'Chill lo-fi beat, warm and relaxed',
          'Upbeat pop, bright and fun',
          'Tense cinematic suspense',
          'Funny bouncy cartoon music',
          'Calm acoustic guitar',
        ],
        lengths: [fit, 15, 30, 60],
        initialLength: fit,
      ),
    );
    if (req == null || !mounted) return;
    final out = _newSoundPath('.mp3');
    final client = ref.read(elevenLabsProvider);
    await withBusy(
      context,
      'Composing… this can take a minute.',
      () => client.music(key, prompt: req.prompt, seconds: req.seconds ?? fit, outPath: out),
    );
    if (!mounted) return;
    await _addSoundFile(out, AudioKind.music, _shortName(req.prompt));
  }

  // MARK: Auto enhance

  /// Sets the light, colour and sharpness of the selected picture to suit the frame at the
  /// playhead. [face]: also brighten your face if it sits too dark.
  Future<void> _autoEnhance({required bool face}) async {
    final target = _adjustTarget;
    final source = target == PaneKind.source;
    if (source && _p.sourceIsImage) {
      _snack('Auto enhance works on videos; use the sliders for a photo.');
      return;
    }
    final paths = ref.read(appPathsProvider);
    final file = paths.abs(source ? _p.sourceFile : _p.cameraFile);
    final at = source ? sourceAt(sourceSegments(_p), _takePosition) : _takePosition;
    setState(() => _analyzing = true);
    try {
      final s = await _composer.suggestAdjust(file, at, face: face);
      if (!mounted) return;
      final current = source ? _p.edit.sourceAdjust : _p.edit.cameraAdjust;
      final next = current.copyWith(
        brightness: s.brightness,
        vibrance: s.vibrance ?? 0,
        shadows: s.shadows ?? 0,
        highlights: s.highlights ?? 0,
        sharpen: s.sharpen ?? 0,
      );
      _change(
        _p.copyWith(
          edit: source ? _p.edit.copyWith(sourceAdjust: next) : _p.edit.copyWith(cameraAdjust: next),
        ),
      );
    } on PlatformException catch (e) {
      _snack(e.message ?? "This frame couldn't be read.");
    } finally {
      if (mounted) setState(() => _analyzing = false);
    }
  }

  // MARK: AI clipper

  Future<void> _findHighlights() async {
    setState(() => _clipping = true);
    try {
      final paths = ref.read(appPathsProvider);
      final a = await _composer.analyzeTake(paths.abs(_p.cameraFile));
      if (!mounted) return;
      final picks = findHighlights(
        takeDuration: _p.cameraDuration,
        length: _clipLength,
        words: _p.edit.captions.words,
        moments: [for (final m in a.moments) Moment(m.start, m.end, m.kind, m.confidence)],
        loudness: a.loudness,
        step: a.step,
      );
      setState(() => _highlights = picks);
      if (!_p.edit.captions.hasTranscript) {
        _snack('Tip: transcribe in Captions first, so clips start and end on whole words.');
      }
    } on PlatformException catch (e) {
      _snack(e.message ?? "The take couldn't be listened to.");
    } finally {
      if (mounted) setState(() => _clipping = false);
    }
  }

  void _useHighlight(Highlight h) {
    final clips = clipsFor(h, _p.edit.clips, _p.cameraDuration);
    _change(_p.copyWith(edit: _p.edit.copyWith(clips: clips)), takeTime: clips.first.start);
    setState(() {
      _tool = EditorTool.none;
      _highlights = null;
    });
    _snack('The video is now ${formatDuration(outputDuration(clips))}. Undo brings the rest back.');
  }

  // MARK: Translating captions

  Future<void> _translateCaptions() async {
    final cues = _p.edit.captions.cues;
    if (cues.isEmpty) return;
    final lang = await showModalBottomSheet<(String, String)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.6,
        child: ListView(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Translate captions into', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            for (final l in kCaptionLanguages)
              ListTile(title: Text(l.$2), onTap: () => Navigator.pop(context, l)),
          ],
        ),
      ),
    );
    if (lang == null || !mounted) return;
    final texts = [for (final c in cues) c.text];
    List<String>? out;
    String? onDeviceProblem;
    try {
      out = await withBusy(context, 'Translating on the iPhone…', () => _composer.translateTexts(texts, lang.$1));
    } on PlatformException catch (e) {
      onDeviceProblem = e.message;
    }
    if (out == null) {
      // Apple's translation can't do it here: Claude can, with a key.
      if (!mounted) return;
      final key = ref.read(featureFlagsProvider).usesAi(AiService.claude)
          ? (await ref.read(aiKeysProvider.future))[AiService.claude]
          : null;
      if (key == null) {
        _snack(onDeviceProblem ?? "The captions couldn't be translated.");
        return;
      }
      if (!mounted) return;
      try {
        final claude = ref.read(claudeProvider);
        out = await withBusy(context, 'Translating with Claude…', () => claude.translate(key, texts: texts, language: lang.$2));
      } on AiException catch (e) {
        _snack(e.message);
        return;
      }
    }
    if (out == null || !mounted) return;
    final translated = [for (var i = 0; i < cues.length; i++) cues[i].withText(out[i])];
    _setCaptions(_p.edit.captions.copyWith(cues: translated));
    _snack('Captions are in ${lang.$2}. Undo brings the original back.');
  }

  // MARK: Carousel

  /// Saves [count] frames spread across the finished video to Photos.
  Future<void> _saveCarousel() async {
    final count = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Carousel', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Saves frames spread across the finished video to Photos, ready for a carousel post.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  for (final n in const [4, 6, 8, 10])
                    ActionChip(label: Text('$n pictures'), onPressed: () => Navigator.pop(context, n)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (count == null || !mounted) return;
    if (!await Gal.hasPermission() && !await Gal.requestPermission()) return;
    if (!mounted) return;
    final paths = ref.read(appPathsProvider);
    final total = outputDuration(_clips);
    final dir = path.join(paths.projectDir(_p.id), 'carousel');
    try {
      await withBusy(context, 'Saving $count pictures…', () async {
        final request = buildExportRequest(
          project: _p,
          aspect: _aspect,
          spec: _spec,
          sourcePath: paths.abs(_p.sourceFile),
          cameraPath: paths.abs(_p.cameraFile),
          outputPath: '',
          resolve: paths.abs,
        );
        for (var i = 0; i < count; i++) {
          final at = total * (i + 0.5) / count;
          final out = path.join(dir, 'frame_${i + 1}.jpg');
          await _composer.renderFrame(request, at, out);
          await Gal.putImage(out, album: 'Reaction Studio');
        }
      });
      _snack('$count pictures saved to Photos.');
    } on PlatformException catch (e) {
      _snack(e.message ?? "The pictures couldn't be saved.");
    } on GalException catch (e) {
      _snack(e.type.message);
    }
  }

  // MARK: Cover

  Future<void> _editCover() async {
    if (_recordingVoice || _exporting) return;
    if (_playing) await _togglePlay();
    if (!mounted) return;
    final result = await Navigator.of(context).push<CoverResult>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => CoverEditor(
          project: _p,
          initialTime: _takePosition,
          paths: ref.read(appPathsProvider),
          composer: _composer,
          onCarousel: _saveCarousel,
        ),
      ),
    );
    if (result == null || !mounted) return;
    _change(_p.copyWith(edit: _p.edit.withCover(result.cover)));
  }

  /// Draws the cover at full size into [out] and returns its time on the finished video.
  Future<double> _renderCover(ReactionProject project, String out) async {
    final paths = ref.read(appPathsProvider);
    final (request, at) = buildCoverRequest(
      project: project,
      aspect: project.aspect,
      spec: project.layoutFor(project.aspect),
      sourcePath: paths.abs(project.sourceFile),
      cameraPath: paths.abs(project.cameraFile),
      resolve: paths.abs,
    );
    await _composer.renderFrame(request, at, out);
    return at;
  }

  // MARK: Effects

  void _addEffect(EffectKind kind) {
    final (start, end) = _newOverlayTimes(kind.defaultLength);
    final item = EffectItem(id: const Uuid().v4(), kind: kind, start: start, end: end);
    _change(_p.copyWith(edit: _p.edit.copyWith(effects: [..._p.edit.effects, item])));
    _selectEffect(item.id);
  }

  void _selectEffect(String? id) {
    setState(() {
      _selectedEffect = id;
      _selectedSound = null;
      _selectedOverlay = null;
      _selectedClip = null;
      _videoSelection = null;
      _tool = id == null ? EditorTool.none : EditorTool.effect;
    });
    final item = _p.edit.effect(id);
    if (item != null && (_takePosition < item.start || _takePosition >= item.end)) {
      _seekTo(takeToOutput(_clips, math.min(item.start + 0.05, item.end)));
    }
  }

  void _setEffect(EffectItem item, {String? group}) =>
      _change(_p.copyWith(edit: _p.edit.withEffect(item)), group: group);

  void _deleteEffect(String id) {
    _change(_p.copyWith(edit: _p.edit.copyWith(effects: [for (final e in _p.edit.effects) if (e.id != id) e])));
    _selectEffect(null);
  }

  void _effectStartHere(EffectItem item) {
    final t = _takePosition;
    if (t >= item.end - EffectItem.minLength) {
      _snack('Move the playhead before where it ends.');
      return;
    }
    _setEffect(item.copyWith(start: t));
  }

  void _effectEndHere(EffectItem item) {
    final t = _takePosition;
    if (t <= item.start + EffectItem.minLength) {
      _snack('Move the playhead after where it starts.');
      return;
    }
    _setEffect(item.copyWith(end: t));
  }

  // MARK: Voice-over

  Future<void> _startVoiceover() async {
    final id = _previewId;
    if (id == null) return;
    final total = outputDuration(_clips);
    if (total - _position < 0.5) await _composer.previewSeek(id, 0).then((_) => setState(() => _position = 0));
    await _composer.previewPause(id);
    final out = _newSoundPath('.m4a');
    await _composer.startVoiceRecording(out);
    await _composer.previewSetMuted(id, true);
    await _composer.previewPlay(id);
    setState(() {
      _recordingVoice = true;
      _voiceFile = out;
      _voiceStart = _position;
      _voiceStartedAt = DateTime.now();
      _tool = EditorTool.none;
      _selectedClip = null;
      _selectedOverlay = null;
      _selectedSound = null;
      _videoSelection = null;
    });
    _voiceTicker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _stopVoiceover() async {
    final id = _previewId;
    _voiceTicker?.cancel();
    final length = await _composer.stopVoiceRecording();
    if (id != null) {
      await _composer.previewPause(id);
      await _composer.previewSetMuted(id, false);
    }
    final file = _voiceFile;
    setState(() {
      _recordingVoice = false;
      _voiceFile = null;
    });
    if (file == null || length < 0.3 || !File(file).existsSync()) {
      _snack('Nothing was recorded.');
      return;
    }
    final item = AudioItem.added(
      id: const Uuid().v4(),
      kind: AudioKind.voiceover,
      file: ref.read(appPathsProvider).rel(file),
      name: 'Voice-over',
      start: _voiceStart,
      fileDuration: length,
    );
    _change(_p.copyWith(edit: _p.edit.copyWith(audio: [..._p.edit.audio, item])));
    _selectSound(item.id);
  }

  Future<void> _whistle() async {
    if (_recordingVoice || _exporting) return;
    if (_previewId != null) await _composer.previewPause(_previewId!);
    if (!mounted) return;
    final paths = ref.read(appPathsProvider);
    final project = _p;
    final file = paths.abs(project.cameraFile);
    final saved = project.edit.whistles;
    try {
      final notes = saved?.notes ?? await withBusy(context, 'Finding whistle pitches…', () => _composer.scanWhistles(file));
      if (!mounted || notes == null) return;
      final choice = await showModalBottomSheet<WhistleChoice>(
        context: context,
        isScrollControlled: true, useSafeArea: true, showDragHandle: true,
        builder: (_) => FractionallySizedBox(heightFactor: 0.88,child: WhistleSheet(
          track: saved ?? WhistleTrack(notes: notes), clips: _clips, position: _position,
          muted: project.micVolume == 0, cleanVoice: project.edit.cleanVoice,
        )),
      );
      if (!mounted || choice == null || _p.edit != project.edit) return;
      var track = choice.track;
      final tones = track.active.where((n) => n.hz.isNotEmpty).toList();
      if (track.preset != WhistlePreset.natural && tones.isNotEmpty) {
        if (saved?.enhanced != null && saved!.preset == track.preset &&
            listEquals(saved.active.where((n) => n.hz.isNotEmpty).toList(),tones)) {
          track = track.withFile(saved.enhanced);
        } else {
          final out = _newSoundPath('.caf');
          final written = await withBusy(context,'Enhancing your whistle…',() async {
            await Directory(_soundsDir).create(recursive:true);
            try {
              await _composer.enhanceWhistles(file,out,tones,track.preset.name);
              return paths.rel(out);
            } catch (_) {
              await File(out).delete().catchError((_)=>File(out));
              rethrow;
            }
          });
          if (!mounted || written == null) return;
          track = track.withFile(written);
        }
      }
      final edit = _p.edit.copyWith(whistles:track,cleanVoice:track.enhanced == null && _p.edit.cleanVoice);
      final seek = choice.seek;
      if (edit != _p.edit) {
        _change(_p.copyWith(edit:edit),takeTime:seek==null?null:outputToTake(_clips,seek));
      }
      if (seek != null) _seekTo(seek);
    } on PlatformException catch (e) {
      _snack(e.message ?? 'Could not process the camera mic.');
    } on FileSystemException {
      _snack('Could not save the whistle audio. Check free storage.');
    }
  }

  // MARK: Reaction review

  Future<void> _review() async {
    if (_recordingVoice || _exporting) return;
    if (_previewId != null) await _composer.previewPause(_previewId!);
    if (!mounted) return;
    final project = _p;
    final features = ref.read(featureFlagsProvider);
    final choice = await showModalBottomSheet<ReviewChoice>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.88,
        child: ReviewSheet(
          project: project,
          composer: _composer,
          request: _previewRequest,
          features: features,
          position: _position,
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (_p.edit != project.edit) {
      _snack('The edit changed during review. Run Review again.');
      return;
    }
    switch (choice.action) {
      case ReviewAction.whistle:
        await _whistle();
      case ReviewAction.solo:
        _openTool(EditorTool.none);
        final spans = keptRanges(_clips,choice.at,choice.at+4);
        _editTiming((base) => pauseForCommentary(base,[for(final s in spans) (s.start,s.end)],_p.syncOffset),
          unchanged: 'The source is already paused there.');
        _seekTo(choice.at);
      case ReviewAction.seek:
        _openTool(EditorTool.none);
        _seekTo(choice.at);
      case ReviewAction.audio:
        _openTool(EditorTool.audio);
      case ReviewAction.pause:
        _openTool(EditorTool.none);
        _editTiming(
          (base) => pauseForCommentary(base, choice.review.pauseRanges, _p.syncOffset),
          unchanged: 'The source is already paused there.',
        );
      case ReviewAction.duck:
        if (commentaryIntervals(_p).isEmpty && !_p.edit.captions.hasTranscript) {
          await _transcribe(showCaptions: false);
        }
        if (!mounted || commentaryIntervals(_p).isEmpty) return;
        _setCaptions(_p.edit.captions.copyWith(duck: true));
        _openTool(EditorTool.audio);
      case ReviewAction.record:
        final at = outputDuration(_clips) - choice.at < 0.5 ? 0.0 : choice.at;
        _seekTo(at);
        final record = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Voice-over at ${formatDuration(at)}'),
            content: const Text('The preview will play silently while you record. Tap Stop to add your voice.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Start recording')),
            ],
          ),
        );
        if (!mounted || record != true) return;
        try {
          await _startVoiceover();
        } on PlatformException catch (e) {
          _snack(e.message ?? 'Unable to start recording.');
        }
    }
  }

  Future<void> _separateSource({bool local = false}) async {
    try {
      final stems = await prepareStems(context, ref, _p, local: local);
      if (!mounted || stems == null) return;
      _change(_p.copyWith(edit: _p.edit.copyWith(stems: stems)));
      _snack('Vocals selected. Adjust Video and Backing in Audio to set the mix.');
    } on PlatformException catch (e) {
      _snack(e.message ?? 'Could not read the source audio.');
    } on AiException catch (e) {
      _snack(e.message);
    } on FileSystemException {
      _snack('Could not save the tracks. Check the available space.');
    }
  }

  // MARK: Clean voice (ElevenLabs)

  Future<void> _setCleanVoice(bool on) async {
    final edit = _p.edit;
    if (!on || edit.cleanVoiceFile != null && File(ref.read(appPathsProvider).abs(edit.cleanVoiceFile!)).existsSync()) {
      _change(_p.copyWith(edit: edit.withCleanVoice(edit.cleanVoiceFile, on: on)));
      return;
    }
    final key = await keyFor(context, ref, AiService.elevenLabs, 'Clean up my voice');
    if (key == null || !mounted) return;
    final paths = ref.read(appPathsProvider);
    final dir = paths.projectDir(_p.id);
    final client = ref.read(elevenLabsProvider);
    try {
      final written = await withBusy(context, 'Cleaning up your voice…', () async {
        final raw = path.join(dir, 'voice_raw.m4a');
        await _composer.extractAudio(paths.abs(_p.cameraFile), raw);
        final out = await client.isolateVoice(key, inPath: raw, outPath: path.join(dir, 'voice_clean.mp3'));
        await File(raw).delete().catchError((_) => File(raw));
        return out;
      });
      if (written == null || !mounted) return;
      _change(_p.copyWith(edit: _p.edit.withCleanVoice(paths.rel(written), on: true)));
      _snack('Your voice is cleaned up. Switch it off to hear the original.');
    } on AiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? "Your voice couldn't be cleaned up.");
    }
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
      resolve: paths.abs,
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
      String? coverFile;
      int? coverAtMs;
      if (project.edit.cover != null) {
        try {
          final cover = ExportRecord.coverPathFor(file);
          final at = await _renderCover(project, cover);
          if (project.edit.cover!.photoFile == null) coverAtMs = (at * 1000).round();
          coverFile = paths.rel(cover);
        } on PlatformException {
          _snack('Video exported without a cover. Check your cover and export again to include it.');
        }
      }
      ref.read(usageReporterProvider).report('export', detail: _aspect.label);
      final record = ExportRecord(
        file: paths.rel(file),
        aspect: project.aspect,
        createdAt: DateTime.now(),
        coverFile: coverFile,
        coverAtMs: coverAtMs,
      );
      final next = _p.copyWith(exports: [record, ..._p.exports]);
      setState(() => _project = next);
      await _library.upsertProject(next);
      if (mounted) _openExport(record);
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

  /// What you say in the kept parts of the take, for writing the post.
  static String _spokenText(ReactionProject p) {
    final clips = effectiveClips(p.edit.clips, p.cameraDuration);
    return [
      for (final w in p.edit.captions.words)
        if (clips.any((c) => w.start >= c.start && w.start < c.end)) w.text,
    ].join(' ');
  }

  void _openExport(ExportRecord record) {
    final paths = ref.read(appPathsProvider);
    final cover = record.existingCoverFile((file) => File(paths.abs(file)).existsSync());
    if (cover == null && record.coverFile != null) {
      _snack('The saved cover is missing. Export the video again to include a cover.');
    }
    unawaited(
      context.push(
        '/player',
        extra: PlayerArgs(
          path: paths.abs(record.file),
          title: '${_p.sourceTitle} (${record.aspect.label})',
          transcript: _spokenText(_p),
          coverPath: cover == null ? null : paths.abs(cover),
          coverAtMs: record.coverAtMs,
          projectId: _p.id,
        ),
      ),
    );
  }

  Future<void> _showExportSheet() async {
    final go = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => ExportSheet(
        project: _p,
        onReview: _p.standalone ? null : _review,
        // The sheet is closed by now, so navigate from the editor.
        onOpen: _openExport,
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
      // Text is typed in sheets and dialogs, which move above the keyboard themselves; the
      // preview and timeline stay put.
      resizeToAvoidBottomInset: false,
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
                    onPressed: _exporting || _recordingVoice ? null : _showExportSheet,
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
              if (_avatarJobs > 0)
                const Padding(
                  padding: EdgeInsets.only(left: 10),
                  child: Tooltip(
                    message: 'HeyGen is making your avatar video',
                    child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                ),
              const Spacer(),
              AspectPill(value: _aspect, onChanged: _setAspect),
              const SizedBox(width: 12),
            ],
          ),
          EditorTimeline(
            onCover: !_recordingVoice && ref.watch(featureFlagsProvider).on(AppFeature.editCover) ? _editCover : null,
            coverPath: switch (project.edit.cover?.previewFile ?? project.thumbFile) {
              final file? => ref.read(appPathsProvider).abs(file),
              null => _thumbs.firstOrNull?.path,
            },
            clips: clips,
            pieces: outputPieces(_segmentsFor(project), clips),
            takeDuration: project.cameraDuration,
            position: _position,
            playing: _playing,
            thumbs: _thumbs,
            cameraAspect: _cameraAspect,
            sourceIsImage: project.sourceIsImage,
            standalone: project.standalone,
            whistleMarkers: [
              for (final n in project.edit.whistles?.active ?? const <WhistleSpec>[])
                (takeToOutput(_clips,n.start), takeToOutput(_clips,n.end)),
            ],
            sourceKeys: [for (final k in project.edit.sourceZoom.keys) k.t],
            cameraKeys: [for (final k in project.edit.cameraZoom.keys) k.t],
            selectedClip: _selectedClip,
            onScrub: _onScrub,
            onScrubEnd: () => _scrubbing = false,
            onSelectClip: (i) => setState(() {
              _selectedClip = i;
              _videoSelection = null;
              if (i != null) {
                _tool = EditorTool.none;
                _selectedOverlay = null;
              }
            }),
            onTrimStart: _record,
            onTrimEnd: _trimmed,
            cues: project.edit.captions.show ? project.edit.captions.cues : const [],
            overlays: project.edit.overlays,
            selectedOverlay: _selectedOverlay,
            onSelectOverlay: _selectOverlay,
            onSelectVideo: project.hasSourceVideo ? _selectVideo : null,
            videoHighlights: _videoHighlights(project, clips),
            sounds: [
              for (final a in project.edit.audio)
                if (audioSpan(a, clips) case final span?)
                  TimelineSound(a.id, span.$1, span.$2, a.name, a.kind),
            ],
            selectedSound: _selectedSound,
            onSelectSound: _selectSound,
            effects: [
              for (final e in project.edit.effects)
                if (takeToOutput(clips, e.end) - takeToOutput(clips, e.start) > 0.01)
                  TimelineEffect(e.id, takeToOutput(clips, e.start), takeToOutput(clips, e.end), e.kind),
            ],
            selectedEffect: _selectedEffect,
            onSelectEffect: _selectEffect,
            cuts: project.edit.transition == CutTransition.none ? const [] : clipOutputStarts(clips).skip(1).toList(),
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
              if (_tool != EditorTool.zoom)
                OverlayLayer(
                  overlays: project.edit.overlays,
                  takeTime: _takePosition,
                  selectedId: _selectedOverlay,
                  onSelect: _selectOverlay,
                  onGestureStart: _record,
                  onChanged: (o) => _apply(_p.copyWith(edit: _p.edit.withOverlay(o))),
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
            standalone: project.standalone,
            spec: spec,
            onChanged: (s, {group}) => _setSpec(s, group: group),
            cutout: project.edit.cameraCutout,
            onCutout: (v) => _change(_p.copyWith(edit: _p.edit.copyWith(cameraCutout: v))),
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
            onDuck: (v) => _setCaptions(_p.edit.captions.copyWith(duck: v)),
            onDuckLevel: (v) => _setCaptions(_p.edit.captions.copyWith(duckLevel: v), group: 'duckLevel'),
            onCleanVoice: _setCleanVoice,
            onSeparate: ref.watch(featureFlagsProvider).on(AppFeature.aiFal) ? _separateSource : null,
            onImportStems: () => _separateSource(local: true),
            onStems: (stems, group) => _change(
              _p.copyWith(edit: _p.edit.copyWith(stems: stems)),
              group: group,
            ),
            hasElevenLabsKey: ref.watch(aiKeysProvider).value?.containsKey(AiService.elevenLabs) ?? false,
          ),
        );
      case EditorTool.captions:
        return ToolPanel(
          title: 'Captions',
          onDone: () => _openTool(EditorTool.none),
          child: CaptionsPanel(
            captions: project.edit.captions,
            transcribing: _transcribing,
            onTranscribe: _transcribe,
            onChanged: (c, {group}) => _setCaptions(c, group: group),
            onEdit: _editCaptions,
            onTranslate: _translateCaptions,
          ),
        );
      case EditorTool.adjust:
        final adjust = _adjustTarget == PaneKind.source ? project.edit.sourceAdjust : project.edit.cameraAdjust;
        return ToolPanel(
          title: 'Adjust',
          onDone: () => _openTool(EditorTool.none),
          child: AdjustPanel(
            target: _adjustTarget,
            sourceShown: spec.type != LayoutType.cameraOnly,
            adjust: adjust,
            onTarget: (k) => setState(() => _adjustTarget = k),
            analyzing: _analyzing,
            onAutoEnhance: () => _autoEnhance(face: false),
            onLightFace: () => _autoEnhance(face: true),
            onChanged: (a, {group}) => _change(
              _p.copyWith(
                edit: _adjustTarget == PaneKind.source
                    ? _p.edit.copyWith(sourceAdjust: a)
                    : _p.edit.copyWith(cameraAdjust: a),
              ),
              group: group,
            ),
          ),
        );
      case EditorTool.overlay:
        final item = project.edit.overlay(_selectedOverlay);
        if (item == null) return const SizedBox(height: 72);
        return ToolPanel(
          title: switch (item.type) {
            OverlayType.text => 'Text',
            OverlayType.image => 'Picture',
            OverlayType.video => 'Video',
          },
          onDone: () => _selectOverlay(null),
          child: OverlayPanel(
            item: item,
            onChanged: (o, {group}) => _setOverlay(o, group: group),
            onEditText: () => _editText(item),
            onStartHere: () => _overlayStartHere(item),
            onEndHere: () => _overlayEndHere(item),
            onDelete: () => _deleteOverlay(item.id),
            onAiEdit: () => _aiEditPicture(item),
            onAiExpand: () => _aiExpandPicture(item),
            onAiUpscale: () => _aiUpscalePicture(item),
            aiNeedsKey: !(ref.watch(aiKeysProvider).value?.containsKey(AiService.fal) ?? false),
          ),
        );
      case EditorTool.video:
        final base = baseTiming(project);
        return ToolPanel(
          title: 'Video',
          onDone: () => _openTool(EditorTool.none),
          child: VideoPanel(
            startsAt: base.isEmpty ? 0 : base.first.sourceStart,
            videoLength: project.sourceDuration,
            edited: project.edit.sourceTiming != null,
            onStartsAt: (v) => _editTiming((b) => startVideoAt(b, v), group: 'videoStart'),
            onReset: () => _change(_p.copyWith(edit: _p.edit.withSourceTiming(null))),
          ),
        );
      case EditorTool.autoCut:
        return ToolPanel(
          title: 'AutoCut',
          onDone: () => _openTool(EditorTool.none),
          child: AutoCutPanel(
            hasTranscript: project.edit.captions.hasTranscript,
            transcribing: _transcribing,
            options: _autoCut,
            result: _autoCutResult(project),
            durationBefore: outputDuration(_clips),
            onOptions: (o) => setState(() => _autoCut = o),
            onTranscribe: () => _transcribe(showCaptions: false),
            onApply: _applyAutoCut,
          ),
        );
      case EditorTool.clipper:
        return ToolPanel(
          title: 'AI clipper',
          onDone: () => _openTool(EditorTool.none),
          child: ClipperPanel(
            length: _clipLength,
            busy: _clipping,
            picks: _highlights,
            onLength: (v) => setState(() {
              _clipLength = v;
              _highlights = null;
            }),
            onFind: _findHighlights,
            onPreview: (h) => _seekTo(takeToOutput(_clips, h.start)),
            onUse: _useHighlight,
          ),
        );
      case EditorTool.effects:
        return ToolPanel(
          title: 'Effects',
          onDone: () => _openTool(EditorTool.none),
          child: EffectsPanel(
            transition: project.edit.transition,
            transitionDuration: project.edit.transitionDuration,
            hasCuts: _clips.length > 1,
            onAdd: _addEffect,
            onTransition: (t) => _change(_p.copyWith(edit: _p.edit.copyWith(transition: t))),
            onTransitionDuration: (v) => _change(_p.copyWith(edit: _p.edit.copyWith(transitionDuration: v))),
          ),
        );
      case EditorTool.effect:
        final effect = project.edit.effect(_selectedEffect);
        if (effect == null) return const SizedBox(height: 72);
        return ToolPanel(
          title: effect.kind.label,
          onDone: () => _selectEffect(null),
          child: EffectPanel(
            item: effect,
            onChanged: (e, {group}) => _setEffect(e, group: group),
            onStartHere: () => _effectStartHere(effect),
            onEndHere: () => _effectEndHere(effect),
            onDelete: () => _deleteEffect(effect.id),
          ),
        );
      case EditorTool.sound:
        final item = project.edit.sound(_selectedSound);
        if (item == null) return const SizedBox(height: 72);
        return ToolPanel(
          title: switch (item.kind) {
            AudioKind.music => 'Music',
            AudioKind.effect => 'Sound effect',
            AudioKind.voiceover => 'Voice-over',
            AudioKind.speech => 'Speech',
            AudioKind.extracted => 'Sound',
          },
          onDone: () => _selectSound(null),
          child: SoundPanel(
            item: item,
            hasTranscript: commentaryIntervals(project).isNotEmpty,
            onChanged: (a, {group}) => _setSound(a, group: group),
            onStartHere: () => _soundStartHere(item),
            onEndHere: () => _soundEndHere(item),
            onDelete: () => _deleteSound(item.id),
            onFindSpeech: () => _transcribe(showCaptions: false),
          ),
        );
      case EditorTool.none:
        if (_recordingVoice) {
          final elapsed = DateTime.now().difference(_voiceStartedAt).inMilliseconds / 1000;
          return SizedBox(
            height: 72,
            child: Row(
              children: [
                const SizedBox(width: 16),
                const Icon(Icons.fiber_manual_record, color: Colors.redAccent),
                const SizedBox(width: 8),
                Text('Recording ${formatDuration(elapsed)}', style: const TextStyle(fontWeight: FontWeight.w600)),
                const Spacer(),
                FilledButton.icon(
                  onPressed: _stopVoiceover,
                  icon: const Icon(Icons.stop),
                  label: const Text('Stop'),
                ),
                const SizedBox(width: 16),
              ],
            ),
          );
        }
        if (_videoSelection != null && project.hasSourceVideo) {
          final piece = baseTiming(project)[_selectedPiece];
          return ToolBar(
            items: [
              ToolItem(Icons.content_cut, 'Split video', _splitVideo),
              piece.freeze
                  ? ToolItem(Icons.play_arrow, 'Play', _togglePause)
                  : ToolItem(Icons.pause, 'Pause', _togglePause),
              if (!piece.freeze)
                ToolItem(Icons.replay, 'Replay 3s', () {
                  _editTiming(
                    (b) => replaySource(b, _takePosition - _p.syncOffset, 3),
                    unchanged: 'Move the playhead inside a playing stretch of the video.',
                  );
                  setState(() => _videoSelection = null);
                }),
              if (!piece.freeze) ToolItem(Icons.fast_forward, 'Skip', _skipVideo),
              if (!piece.freeze) ToolItem(Icons.speed, 'Speed ${_speedLabel(piece.speed)}×', _chooseSpeed),
              ToolItem(Icons.stop_circle_outlined, 'End here', _endVideoHere),
              ToolItem(Icons.check, 'Done', () => setState(() => _videoSelection = null)),
            ],
          );
        }
        final selected = _selectedClip;
        final features = ref.watch(featureFlagsProvider);
        bool on(AppFeature f) => features.on(f);
        return ToolBar(
          items: selected != null
              ? [
                  ToolItem(Icons.content_cut, 'Split', _split),
                  ToolItem(Icons.delete_outline, 'Delete', _deleteClip),
                  ToolItem(Icons.check, 'Done', () => setState(() => _selectedClip = null)),
                ]
              : [
                  ToolItem(Icons.content_cut, 'Split', _split),
                  if (!project.standalone) ToolItem(Icons.fact_check_outlined, 'Review', _review),
                  if (!project.standalone && on(AppFeature.editAudio)) ToolItem(Icons.graphic_eq, 'Whistle', _whistle),
                  if (on(AppFeature.editAutoCut))
                    ToolItem(Icons.auto_fix_high, 'AutoCut', () => _openTool(EditorTool.autoCut)),
                  if (on(AppFeature.editClipper))
                    ToolItem(Icons.movie_filter_outlined, 'AI clipper', () => _openTool(EditorTool.clipper)),
                  if (on(AppFeature.editSounds)) ToolItem(Icons.library_music_outlined, 'Sounds', _openSounds),
                  if (on(AppFeature.editEffects))
                    ToolItem(Icons.auto_awesome_outlined, 'Effects', () => _openTool(EditorTool.effects)),
                  if (on(AppFeature.editCover))
                    ToolItem(Icons.image_outlined, 'Cover', _editCover),
                  if (on(AppFeature.editLayout))
                    ToolItem(Icons.dashboard_outlined, 'Layout', () => _openTool(EditorTool.layout)),
                  if (project.hasSourceVideo && on(AppFeature.editVideo))
                    ToolItem(Icons.video_settings, 'Video', () => _openTool(EditorTool.video)),
                  if (on(AppFeature.editCaptions))
                    ToolItem(Icons.subtitles_outlined, 'Captions', () => _openTool(EditorTool.captions)),
                  if (on(AppFeature.editText)) ToolItem(Icons.title, 'Text', _addText),
                  if (on(AppFeature.editMedia)) ToolItem(Icons.add_photo_alternate_outlined, 'Media', _openMedia),
                  if (on(AppFeature.editZoom)) ToolItem(Icons.zoom_in, 'Zoom', () => _openTool(EditorTool.zoom)),
                  if (on(AppFeature.editAdjust)) ToolItem(Icons.tune, 'Adjust', () => _openTool(EditorTool.adjust)),
                  if (on(AppFeature.editBackground))
                    ToolItem(Icons.format_color_fill, 'Background', () => _openTool(EditorTool.background)),
                  if (on(AppFeature.editAudio))
                    ToolItem(Icons.graphic_eq, 'Audio', () => _openTool(EditorTool.audio)),
                ],
        );
    }
  }
}
