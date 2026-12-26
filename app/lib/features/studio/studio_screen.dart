import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:screen_mirror/screen_mirror.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/features.dart';
import '../../core/models/export_preset.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/source_item.dart';
import '../../core/models/take_edit.dart';
import '../../core/providers.dart';
import '../../core/services/settings_store.dart';
import '../../core/timeline.dart';
import '../../core/zoom_math.dart';
import '../common/aspect_selector.dart';
import '../common/fit_fill_view.dart';
import '../common/format.dart';
import '../common/layout_picker.dart';
import 'floating_prompter.dart';
import 'lyric_prompt.dart';
import 'recording_controller.dart';
import 'studio_take.dart';
import 'teleprompter.dart';
import 'widgets/reaction_canvas.dart';
import 'zoom_recorder.dart';

class StudioScreen extends ConsumerStatefulWidget {
  const StudioScreen({super.key, required this.sourceId});

  final String sourceId;

  @override
  ConsumerState<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends ConsumerState<StudioScreen> with WidgetsBindingObserver {
  SourceItem? _source;
  VideoPlayerController? _player;
  CameraController? _camera;
  RecordingController? _rec;
  List<CameraDescription> _cameras = const [];
  CameraLensDirection _lens = CameraLensDirection.front;

  late AspectPreset _aspect;
  late LayoutSpec _spec;
  bool _monitorMuted = false;

  // The source picture's zoom now, and over the take.
  ZoomValue _sourceZoom = ZoomValue.none;
  final _takeZoom = TakeZoomRecorder();
  ZoomValue _gestureZoom = ZoomValue.none;
  Offset _gestureFocal = Offset.zero;
  double? _gestureTake;
  RecState _lastRecState = RecState.idle;
  bool _headphones = true;
  bool _flipping = false;
  String? _error;
  Timer? _routeTimer;

  // Screen mode: the source is a Mac screen sent by rv24-mirror.
  bool get _screenMode => widget.sourceId == kLiveScreenSourceId;
  bool get _solo => widget.sourceId == kCameraSourceId;
  bool get _cameraOnly => _spec.type == LayoutType.cameraOnly;
  bool get _useLyrics => _source?.isLyrics == true && _prompter.useLyrics;
  bool get _hasPrompt => _useLyrics ? _cameraOnly && _prompter.show : _prompter.active;
  bool _promptHidden = false;
  bool _editingScript = false;
  ScreenMirror? _mirror;
  int? _textureId;
  MirrorStatus _mirrorStatus = MirrorStatus(state: MirrorState.stopped);
  StreamSubscription<MirrorStatus>? _mirrorSub;
  bool _askingToAllow = false;
  late TeleprompterSettings _prompter = TeleprompterSettings.read(ref.read(prefsProvider));

  void _savePanel(TeleprompterSettings settings) {
    setState(() => _prompter = settings);
    unawaited(settings.writePanel(ref.read(prefsProvider)));
  }

  Future<void> _floatScript() async {
    final rec = _rec;
    final camera = _camera;
    if (!_solo || _flipping || _editingScript || rec?.state != RecState.idle || camera == null) return;
    // Pausing a preview leaves both capture devices in use. Fully release them
    // before handing the script to the system player and opening another app.
    setState(() {
      _rec = null;
      _camera = null;
    });
    rec!.removeListener(_onRec);
    rec.dispose();
    try {
      await camera.dispose();
      if (mounted) await showFloatingPrompter(context, _prompter);
    } on CameraException catch (e) {
      _snack(_cameraMessage(e));
    } finally {
      if (mounted) await _init();
    }
  }

  Future<void> _editScript([int? characterOffset]) async {
    final rec = _rec;
    if (rec == null || _editingScript || (rec.state != RecState.idle && !rec.isActive)) return;
    setState(() => _editingScript = true);
    try {
      // Pausing before opening the keyboard keeps edits out of the take.
      // Leave it paused until the speaker explicitly resumes.
      if (rec.state == RecState.recording) {
        await rec.pauseAll();
      } else if (rec.state == RecState.idle && _useLyrics && _player?.value.isPlaying == true) {
        await rec.toggleSource();
      }
      if (!mounted || (rec.state != RecState.idle && rec.state != RecState.paused)) return;
      final next = await editTeleprompter(
        context,
        _prompter,
        hasLyrics: _source?.isLyrics == true,
        characterOffset: characterOffset,
        duringTake: rec.state == RecState.paused,
      );
      if (next == null || !mounted) return;
      setState(() {
        _prompter = next;
        _promptHidden = false;
      });
      await next.write(ref.read(prefsProvider));
    } on CameraException catch (e) {
      _snack(_cameraMessage(e));
    } finally {
      if (mounted) setState(() => _editingScript = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _aspect = ref.read(settingsProvider).defaultAspect;
    _spec = _solo ? const LayoutSpec(type: LayoutType.cameraOnly) : LayoutSpec.defaultFor(_aspect);
    WakelockPlus.enable();
    _init();
  }

  Future<void> _init() async {
    try {
      SourceItem? source;
      VideoPlayerController? player;
      if (_screenMode) {
        source = _screenSource(1920, 1200);
        await _startMirror();
      } else if (!_solo) {
        final library = await ref.read(libraryProvider.future);
        final found = library.source(widget.sourceId);
        if (found == null) throw StateError('That video or photo is no longer in your library.');
        source = found;
        if (source.isPhoneRecording) {
          _aspect = AspectPreset.closest(source.aspect);
          _spec = const LayoutSpec(type: LayoutType.pip, swap: true, pipX: 0.68, pipWidth: 0.28);
        }
      }
      final paths = ref.read(appPathsProvider);
      // A photo or a screen needs no player.
      if (source != null && !source.isImage && !_screenMode) {
        player = VideoPlayerController.file(
          File(paths.abs(source.file)),
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
        await player.initialize();
        await player.setLooping(false);
      }
      _cameras = await availableCameras();
      if (_cameras.isEmpty) throw StateError('No camera found on this device.');
      final camera = await _openCamera(_lens);
      if (!mounted) {
        await player?.dispose();
        await camera.dispose();
        return;
      }
      setState(() {
        _source = source;
        _player = player;
        _camera = camera;
        _rec = RecordingController(
          camera: camera,
          player: player,
          composer: ref.read(composerProvider),
          mirror: _screenMode ? _mirror : null,
        )..addListener(_onRec);
      });
      if (player != null && source?.isLyrics != true) {
        _checkHeadphones();
        _routeTimer = Timer.periodic(const Duration(seconds: 3), (_) => _checkHeadphones());
      }
    } on CameraException catch (e) {
      if (mounted) setState(() => _error = _cameraMessage(e));
    } catch (e) {
      if (mounted) setState(() => _error = e is StateError ? e.message : e.toString());
    }
  }

  // MARK: screen mode

  /// Stands in for the source while the screen is live; it becomes a real source when a take
  /// is saved.
  SourceItem _screenSource(int width, int height) => SourceItem(
    id: kLiveScreenSourceId,
    title: 'Your Mac screen',
    file: '',
    duration: 0,
    width: width,
    height: height,
    fps: 30,
    origin: 'screen',
    createdAt: DateTime.now(),
  );

  Future<void> _startMirror() async {
    final mirror = ref.read(screenMirrorProvider);
    _mirrorSub = mirror.statuses.listen(_onMirrorStatus);
    final id = await mirror.start(trustedMacs: ref.read(trustedMacsProvider).names);
    _mirror = mirror;
    _textureId = id;
    _mirrorStatus = mirror.status;
  }

  bool get _screenConnected => _mirrorStatus.state == MirrorState.connected;

  void _onMirrorStatus(MirrorStatus status) {
    if (!mounted) return;
    final wasConnected = _screenConnected;
    setState(() {
      _mirrorStatus = status;
      final width = status.width;
      final height = status.height;
      if (status.state == MirrorState.connected && width != null && height != null && _source != null) {
        _source = _screenSource(width, height);
      }
    });
    if (status.state == MirrorState.pending && !_askingToAllow) {
      _askToAllow(status.name ?? 'A Mac');
    }
    if (wasConnected && !_screenConnected && (_rec?.isActive ?? false)) {
      _snack('Your Mac disconnected. The screen keeps its last picture until it reconnects.');
    }
  }

  Future<void> _askToAllow(String name) async {
    _askingToAllow = true;
    final allow = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('Show the screen from "$name"?'),
        content: const Text('It appears in the top window and is recorded with your takes.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("Don't allow")),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Allow')),
        ],
      ),
    );
    _askingToAllow = false;
    await _mirror?.respond(allow: allow == true);
    if (allow == true) await ref.read(trustedMacsProvider).add(name);
  }

  /// Moves the recorded screen into the library as a video and returns it.
  Future<SourceItem> _saveScreenRecording(MirrorRecording screen) async {
    final paths = ref.read(appPathsProvider);
    final composer = ref.read(composerProvider);
    final id = const Uuid().v4();
    final dest = p.join(paths.sourcesDir, '$id.mp4');
    try {
      await File(screen.path).rename(dest);
    } on FileSystemException {
      await File(screen.path).copy(dest);
      await File(screen.path).delete();
    }
    final info = await composer.probe(dest);
    String? thumb;
    try {
      final at = info.durationSec > 2 ? 1.0 : 0.0;
      thumb = paths.rel(await composer.thumbnail(dest, at, p.join(paths.sourcesDir, '$id.jpg')));
    } catch (_) {}
    final now = DateTime.now();
    final item = SourceItem(
      id: id,
      title: 'Screen recording, ${screenRecordingStamp(now)}',
      file: paths.rel(dest),
      thumbFile: thumb,
      duration: info.durationSec,
      width: info.width,
      height: info.height,
      fps: info.fps,
      origin: 'screen',
      createdAt: now,
    );
    await ref.read(libraryProvider.notifier).addSource(item);
    return item;
  }

  Widget _screenView(bool fill) {
    final status = _mirrorStatus;
    final id = _textureId;
    final width = status.width;
    final height = status.height;
    if (_screenConnected && id != null && width != null && height != null) {
      return FitFillView(
        contentSize: Size(width.toDouble(), height.toDouble()),
        fill: fill,
        zoom: _sourceZoom,
        builder: (_) => Texture(textureId: id),
      );
    }
    return _ScreenWaiting(status: status);
  }

  String _cameraMessage(CameraException e) {
    switch (e.code) {
      case 'CameraAccessDenied':
      case 'CameraAccessDeniedWithoutPrompt':
      case 'CameraAccessRestricted':
        return 'Camera access is off. Turn it on in Settings > Reaction Studio > Camera.';
      case 'AudioAccessDenied':
      case 'AudioAccessDeniedWithoutPrompt':
      case 'AudioAccessRestricted':
        return 'Microphone access is off. Turn it on in Settings > Reaction Studio > Microphone.';
      default:
        return 'Camera error: ${e.description ?? e.code}';
    }
  }

  Future<CameraController> _openCamera(CameraLensDirection lens) async {
    final desc = _cameras.firstWhere((c) => c.lensDirection == lens, orElse: () => _cameras.first);
    final quality = ref.read(settingsProvider).cameraQuality;
    final controller = CameraController(
      desc,
      quality == CameraQuality.uhd4k ? ResolutionPreset.ultraHigh : ResolutionPreset.veryHigh,
      enableAudio: true,
    );
    await controller.initialize();
    await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
    await controller.prepareForVideoRecording();
    return controller;
  }

  Future<void> _checkHeadphones() async {
    try {
      final on = await ref.read(composerProvider).isHeadphonesConnected();
      if (mounted && on != _headphones) setState(() => _headphones = on);
    } catch (_) {}
  }

  void _onRec() {
    final state = _rec?.state;
    if (state == RecState.recording && (_lastRecState == RecState.idle || _lastRecState == RecState.countdown)) {
      // The take begins: it starts at the zoom shown now.
      _takeZoom.begin(_sourceZoom);
    }
    if (state != null) _lastRecState = state;
    if (mounted) setState(() {});
  }

  bool get _taking => _rec?.state == RecState.recording || _rec?.state == RecState.paused;

  double get _takeTime => (_rec?.elapsed.inMicroseconds ?? 0) / 1e6;

  void _zoomStart(ScaleStartDetails d) {
    _gestureZoom = _sourceZoom;
    _gestureFocal = d.focalPoint;
    _gestureTake = _taking ? _takeTime : null;
  }

  void _zoomUpdate(ScaleUpdateDetails d, Size window, bool fill, double pictureAspect) {
    setState(
      () => _sourceZoom = gestureZoom(
        _gestureZoom,
        scale: d.scale,
        delta: d.focalPoint - _gestureFocal,
        window: window,
        pictureAspect: pictureAspect,
        fill: fill,
      ),
    );
  }

  void _zoomEnd() => _zoomMoved(_gestureZoom, _sourceZoom, from: _gestureTake);

  void _resetZoom() {
    final before = _sourceZoom;
    setState(() => _sourceZoom = ZoomValue.none);
    _zoomMoved(before, ZoomValue.none, from: _taking ? _takeTime : null);
  }

  /// Keeps a change of the source's zoom: before the take, where it starts; during it, a move.
  void _zoomMoved(ZoomValue before, ZoomValue after, {double? from}) {
    if (_taking) {
      _takeZoom.move(before, after, from: from, now: _takeTime);
    } else {
      _takeZoom.setStart(after);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // iOS stops the camera in the background; save what was recorded.
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (_rec?.state == RecState.countdown) _rec?.cancelCountdown();
      if (_rec?.isActive ?? false) _stopAndSave();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _routeTimer?.cancel();
    _mirrorSub?.cancel();
    if (_screenMode) _mirror?.stop();
    _rec?.removeListener(_onRec);
    _rec?.dispose();
    _player?.dispose();
    _camera?.dispose();
    WakelockPlus.disable();
    super.dispose();
  }

  // MARK: actions

  Future<void> _flipCamera() async {
    final camera = _camera;
    if (camera == null || _flipping || _rec?.state != RecState.idle) return;
    final next = _lens == CameraLensDirection.front ? CameraLensDirection.back : CameraLensDirection.front;
    final desc = _cameras.where((c) => c.lensDirection == next).firstOrNull;
    if (desc == null) return;
    setState(() => _flipping = true);
    try {
      await camera.setDescription(desc);
      await camera.lockCaptureOrientation(DeviceOrientation.portraitUp);
      _lens = next;
    } on CameraException catch (e) {
      _snack(_cameraMessage(e));
    } finally {
      if (mounted) setState(() => _flipping = false);
    }
  }

  Future<void> _record() async {
    final rec = _rec;
    if (rec == null || rec.state != RecState.idle) return;
    if (_screenMode && !_screenConnected) {
      _snack('Connect your Mac first: run "make mirror" in reaction-studio/mirror on the Mac.');
      return;
    }
    try {
      await rec.start(
        countdownSeconds: _hasPrompt && ref.read(featureFlagsProvider).on(AppFeature.teleprompter)
            ? _prompter.countdown
            : 3,
        screenPath: _screenMode ? p.join(Directory.systemTemp.path, 'screen-${const Uuid().v4()}.mp4') : null,
      );
    } on CameraException catch (e) {
      _snack(_cameraMessage(e));
    } catch (e) {
      _snack('Could not start recording: $e');
    }
  }

  Future<void> _stopAndSave() async {
    final rec = _rec;
    var source = _source;
    if (rec == null || !rec.isActive) return;
    final layout = _spec;
    final aspect = _aspect;
    try {
      final result = await rec.stop();
      if (result == null) return;
      var events = result.events;
      if (_screenMode) {
        final screen = result.screen;
        if (screen == null) {
          throw StateError(result.screenError ?? 'The screen was not recorded.');
        }
        source = await _saveScreenRecording(screen);
        events = alignToScreenStart(events, screen.startOffset);
      }
      final paths = ref.read(appPathsProvider);
      final composer = ref.read(composerProvider);
      final id = const Uuid().v4();
      final dir = Directory(paths.projectDir(id));
      await dir.create(recursive: true);
      final ext = p.extension(result.path).isEmpty ? '.mov' : p.extension(result.path);
      final camPath = p.join(dir.path, 'camera$ext');
      try {
        await File(result.path).rename(camPath);
      } on FileSystemException {
        await File(result.path).copy(camPath);
        await File(result.path).delete();
      }
      final info = await composer.probe(camPath);
      String? thumb;
      try {
        final t = info.durationSec > 2 ? 1.0 : 0.0;
        thumb = paths.rel(await composer.thumbnail(camPath, t, p.join(dir.path, 'thumb.jpg')));
      } catch (_) {}
      final project = studioTake(
        id: id,
        source: source,
        cameraFile: paths.rel(camPath),
        camera: info,
        events: calibrate(events, stopwatchSec: result.stopwatchSec, fileSec: info.durationSec),
        aspect: aspect,
        layout: layout,
        thumbFile: thumb,
        edit: TakeEdit(
          sourceZoom: _takeZoom.track(
            shift: (info.durationSec - result.stopwatchSec).clamp(-1.0, 1.0).toDouble(),
            fileSec: info.durationSec,
          ),
        ),
      );
      await ref.read(libraryProvider.notifier).upsertProject(project);
      rec.reset();
      if (mounted) context.pushReplacement('/export/$id');
    } catch (e) {
      rec.reset();
      _snack('Could not save the take: ${e is StateError ? e.message : e}');
    }
  }

  Future<void> _close() async {
    final rec = _rec;
    if (rec != null && rec.isActive) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Stop and save this take?'),
          content: const Text('You are still recording.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep recording')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Stop and save')),
          ],
        ),
      );
      if (discard == true) await _stopAndSave();
      return;
    }
    if (mounted) context.pop();
  }

  void _setAspect(AspectPreset a) {
    if (_rec?.state != RecState.idle) return;
    setState(() {
      _aspect = a;
      if (_cameraOnly) return;
      _spec = LayoutSpec.defaultFor(a).copyWith(mirrorCamera: _spec.mirrorCamera);
    });
  }

  void _setLayout(LayoutType type) {
    if (_solo || _rec?.state == RecState.saving) return;
    setState(() {
      if (type == LayoutType.pip && _spec.type != LayoutType.pip) {
        // Bubble defaults: in a tall frame the source sits in the bubble (TikTok style);
        // in a wide frame your camera does.
        final wide = _aspect.ratio > 1;
        _spec = _spec.copyWith(
          type: type,
          swap: wide,
          pipWidth: wide ? 0.27 : 0.42,
          pipX: wide ? 0.70 : 0.05,
          pipY: wide ? 0.45 : 0.04,
        );
      } else {
        _spec = _spec.copyWith(type: type);
      }
    });
    if (_source?.isLyrics != true) _player?.setVolume(_cameraOnly || _monitorMuted ? 0 : 1);
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  // MARK: UI

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !(_rec?.isActive ?? false),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        // The script sheet handles its keyboard. Keep the viewfinder fixed behind it.
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          child: _error != null
              ? _ErrorView(message: _error!, onClose: () => context.pop())
              : (_rec == null ? const Center(child: CircularProgressIndicator()) : _studio()),
        ),
      ),
    );
  }

  Widget _studio() {
    final rec = _rec!;
    final player = _player;
    final camera = _camera!;
    final source = _source;
    final recording = rec.isActive || rec.state == RecState.saving;
    final prompter = ref.watch(featureFlagsProvider).on(AppFeature.teleprompter);
    final showPrompt = prompter && _hasPrompt;

    return Column(
      children: [
        _topBar(rec, prompter: prompter, showPrompt: showPrompt),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Center(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // Camera only can use the margins beside the picture for a wider reader.
                  Align(
                    widthFactor: _cameraOnly ? null : 1,
                    heightFactor: 1,
                    child: ReactionCanvas(
                      spec: _spec,
                      aspect: _aspect,
                      sourceAspect: source?.aspect ?? _aspect.ratio,
                      onSpecChanged: (s) => setState(() => _spec = s),
                      onSourceTap: rec.toggleSource,
                      onSourceScaleStart: _zoomStart,
                      onSourceScaleUpdate: source == null
                          ? null
                          : (d, window, fill) => _zoomUpdate(d, window, fill, source.aspect),
                      onSourceScaleEnd: _zoomEnd,
                      sourceBuilder: (_, fill) => _sourceView(fill),
                      cameraBuilder: (context, fill, mirror) => _cameraView(camera, fill, mirror),
                      sourceOverlay: _sourceButtons(player),
                    ),
                  ),
                  if (showPrompt)
                    Positioned.fill(
                      top: 6,
                      left: 6,
                      // Leave the source's fit, volume and swap controls accessible.
                      right: _cameraOnly ? 6 : 52,
                      bottom: 6,
                      child: Teleprompter(
                        settings: _prompter,
                        state: rec.state,
                        hidden: _promptHidden,
                        editing: _editingScript,
                        onEdit: _editScript,
                        onPanelChanged: _savePanel,
                        lyrics: _useLyrics && player != null
                            ? LyricPrompt(video: VideoPlayer(player), videoSize: player.value.size)
                            : null,
                        onToggleLyrics: rec.toggleSource,
                      ),
                    ),
                  if (rec.state == RecState.countdown && rec.countdown > 0)
                    IgnorePointer(
                      child: Text(
                        '${rec.countdown}',
                        style: const TextStyle(
                          fontSize: 120,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          shadows: [Shadow(blurRadius: 24, color: Colors.black)],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (player != null && (!_cameraOnly || _useLyrics))
          _SourceScrubber(player: player, onSeek: rec.seekSource, onToggle: rec.toggleSource),
        if (_screenMode) _ScreenStatusLine(status: _mirrorStatus),
        if (!_headphones && !_cameraOnly && !recording && player != null && source?.isLyrics != true)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 2, 16, 4),
            child: Row(
              children: [
                Icon(Icons.headphones, size: 16, color: Colors.amberAccent),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Use headphones so the video\'s sound doesn\'t get into your mic.',
                    style: TextStyle(color: Colors.amberAccent, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 6),
        if (!_solo)
          LayoutPicker(value: _spec.type, onChanged: _setLayout)
        else if (prompter)
          // Keep the same line breaks from rehearsal through recording.
          Visibility.maintain(
            visible: rec.state == RecState.idle || rec.state == RecState.paused,
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _editScript,
                  icon: const Icon(Icons.notes),
                  label: Text(_prompter.script.trim().isEmpty ? 'Add script' : 'Edit script'),
                ),
                if (Platform.isIOS && _prompter.script.trim().isNotEmpty && rec.state == RecState.idle)
                  OutlinedButton.icon(
                    onPressed: _flipping ? null : _floatScript,
                    icon: const Icon(Icons.picture_in_picture_alt),
                    label: const Text('Float'),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 14),
        ConstrainedBox(constraints: const BoxConstraints(minHeight: 84), child: _controls(rec)),
        const SizedBox(height: 14),
      ],
    );
  }

  Widget _sourceView(bool fill) {
    if (_screenMode) return _screenView(fill);
    final source = _source;
    if (source == null) return const SizedBox.shrink();
    final player = _player;
    return FitFillView(
      contentSize: player?.value.size ?? Size(source.width.toDouble(), source.height.toDouble()),
      fill: fill,
      zoom: _sourceZoom,
      builder: (_) => player == null
          ? Image.file(File(ref.read(appPathsProvider).abs(source.file)), fit: BoxFit.fill)
          : VideoPlayer(player),
    );
  }

  Widget _cameraView(CameraController camera, bool fill, bool mirror) {
    final preview = camera.value.previewSize;
    if (!camera.value.isInitialized || preview == null || _flipping) {
      return const ColoredBox(color: Colors.black);
    }
    // previewSize is landscape; the app is portrait.
    return FitFillView(
      contentSize: Size(preview.height, preview.width),
      fill: fill,
      mirror: mirror,
      builder: (_) => CameraPreview(camera),
    );
  }

  Widget _sourceButtons(VideoPlayerController? player) {
    final what = _screenMode ? 'screen' : (player == null ? 'photo' : 'video');
    Widget button(IconData icon, String tip, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: Colors.black38,
        shape: const CircleBorder(),
        child: IconButton(
          tooltip: tip,
          iconSize: 20,
          visualDensity: VisualDensity.compact,
          color: Colors.white,
          icon: Icon(icon),
          onPressed: onTap,
        ),
      ),
    );
    return Align(
      alignment: Alignment.topRight,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (player != null && _source?.isLyrics != true)
              button(
                _monitorMuted ? Icons.volume_off : Icons.volume_up,
                _monitorMuted ? 'Unmute video' : 'Mute video while recording',
                () {
                  setState(() => _monitorMuted = !_monitorMuted);
                  player.setVolume(_monitorMuted ? 0 : 1);
                },
              ),
            if (_sourceZoom != ZoomValue.none) button(Icons.zoom_out_map, 'Reset zoom', _resetZoom),
            button(
              _spec.sourceFill ? Icons.fit_screen : Icons.crop,
              _spec.sourceFill ? 'Fit $what' : 'Fill window',
              () => setState(() => _spec = _spec.copyWith(sourceFill: !_spec.sourceFill)),
            ),
            if (_spec.type != LayoutType.cameraOnly)
              button(
                Icons.swap_vert,
                'Swap windows',
                () => setState(() => _spec = _spec.copyWith(swap: !_spec.swap)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _topBar(RecordingController rec, {required bool prompter, required bool showPrompt}) {
    final active = rec.isActive;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Row(
        children: [
          IconButton(icon: const Icon(Icons.close), tooltip: 'Close', onPressed: _close),
          const Spacer(),
          if (active)
            _RecTimer(elapsed: rec.elapsed, paused: rec.state == RecState.paused)
          else
            AspectPill(value: _aspect, onChanged: _setAspect),
          const Spacer(),
          if (showPrompt)
            IconButton(
              tooltip: _promptHidden ? 'Show teleprompter' : 'Hide teleprompter',
              icon: Icon(_promptHidden ? Icons.visibility_off_outlined : Icons.visibility_outlined),
              onPressed: () => setState(() => _promptHidden = !_promptHidden),
            ),
          if (prompter && !_solo && (rec.state == RecState.idle || rec.state == RecState.paused))
            IconButton(
              icon: Icon(showPrompt ? Icons.subject : Icons.notes),
              tooltip: 'Teleprompter',
              onPressed: _editScript,
            ),
          IconButton(
            icon: const Icon(Icons.cameraswitch_outlined),
            tooltip: 'Flip camera',
            onPressed: rec.state == RecState.idle ? _flipCamera : null,
          ),
        ],
      ),
    );
  }

  Widget _controls(RecordingController rec) {
    switch (rec.state) {
      case RecState.idle:
        return _RecordButton(onTap: _record);
      case RecState.countdown:
        return _RoundButton(icon: Icons.close, label: 'Cancel', onTap: rec.cancelCountdown);
      case RecState.saving:
        return const SizedBox(height: 84, child: Center(child: CircularProgressIndicator()));
      case RecState.recording:
      case RecState.paused:
        final paused = rec.state == RecState.paused;
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _RoundButton(
              icon: paused ? Icons.fiber_manual_record : Icons.pause,
              label: paused ? 'Resume' : 'Pause all',
              onTap: paused ? rec.resumeAll : rec.pauseAll,
            ),
            const SizedBox(width: 36),
            _StopButton(onTap: _stopAndSave),
            if (rec.player != null && (!_cameraOnly || _useLyrics)) ...[
              const SizedBox(width: 36),
              _RoundButton(
                icon: rec.player!.value.isPlaying
                    ? Icons.pause_circle_outline
                    : Icons.play_circle_outline,
                label: _source?.isLyrics == true
                    ? (rec.player!.value.isPlaying ? 'Pause lyrics' : 'Play lyrics')
                    : (rec.player!.value.isPlaying ? 'Pause video' : 'Play video'),
                onTap: paused ? null : rec.toggleSource,
              ),
            ],
          ],
        );
    }
  }
}

class _RecordButton extends StatelessWidget {
  const _RecordButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Start recording',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 84,
          height: 84,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white70, width: 5),
          ),
          padding: const EdgeInsets.all(6),
          child: const DecoratedBox(
            decoration: BoxDecoration(shape: BoxShape.circle, color: Color(0xFFFF3B30)),
          ),
        ),
      ),
    );
  }
}

class _StopButton extends StatelessWidget {
  const _StopButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Stop and save',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 84,
          height: 84,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white70, width: 5),
          ),
          child: Center(
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: const Color(0xFFFF3B30),
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filledTonal(
          iconSize: 28,
          onPressed: onTap,
          icon: Icon(icon),
          tooltip: label,
        ),
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
      ],
    );
  }
}

class _RecTimer extends StatelessWidget {
  const _RecTimer({required this.elapsed, required this.paused});

  final Duration elapsed;
  final bool paused;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: paused ? Colors.white24 : const Color(0xFFFF3B30),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(paused ? Icons.pause : Icons.fiber_manual_record, size: 14),
          const SizedBox(width: 6),
          Text(
            formatDuration(elapsed.inMilliseconds / 1000),
            style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()], fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _SourceScrubber extends StatelessWidget {
  const _SourceScrubber({required this.player, required this.onSeek, required this.onToggle});

  final VideoPlayerController player;
  final Future<void> Function(Duration) onSeek;
  final Future<void> Function() onToggle;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: player,
      builder: (context, v, _) {
        final total = v.duration.inMilliseconds / 1000;
        final pos = (v.position.inMilliseconds / 1000).clamp(0.0, total > 0 ? total : 0.0);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              IconButton(
                icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
                tooltip: v.isPlaying ? 'Pause video' : 'Play video',
                onPressed: onToggle,
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                  ),
                  child: Slider(
                    value: total > 0 ? pos.toDouble() : 0,
                    max: total > 0 ? total : 1,
                    onChanged: total > 0
                        ? (s) => onSeek(Duration(milliseconds: (s * 1000).round()))
                        : null,
                  ),
                ),
              ),
              Text(
                '${formatDuration(pos.toDouble())} / ${formatDuration(total)}',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
              const SizedBox(width: 12),
            ],
          ),
        );
      },
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onClose});

  final String message;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.videocam_off_outlined, size: 48),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 24),
            FilledButton(onPressed: onClose, child: const Text('Back')),
          ],
        ),
      ),
    );
  }
}

/// "7 Dec, 18:40" for screen recording titles.
String screenRecordingStamp(DateTime t) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.day} ${months[t.month - 1]}, ${two(t.hour)}:${two(t.minute)}';
}

/// Shown in the source window until the Mac connects.
class _ScreenWaiting extends StatelessWidget {
  const _ScreenWaiting({required this.status});

  final MirrorStatus status;

  @override
  Widget build(BuildContext context) {
    final pending = status.state == MirrorState.pending;
    return ColoredBox(
      color: const Color(0xFF15131C),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(pending ? Icons.lock_open : Icons.desktop_mac_outlined, color: Colors.white54, size: 36),
              const SizedBox(height: 10),
              Text(
                pending ? 'Allow ${status.name ?? 'your Mac'} to continue' : 'Waiting for your Mac',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
              ),
              if (!pending) ...[
                const SizedBox(height: 8),
                const Text(
                  'On your Mac, run this in the reaction-studio folder:',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(6)),
                  child: const SelectableText(
                    'make -C mirror mirror',
                    style: TextStyle(color: Colors.white, fontFamily: 'Menlo', fontSize: 13),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Connect this iPhone with a cable, or use the same Wi-Fi.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One line under the canvas: which Mac is connected and how.
class _ScreenStatusLine extends StatelessWidget {
  const _ScreenStatusLine({required this.status});

  final MirrorStatus status;

  @override
  Widget build(BuildContext context) {
    final connected = status.state == MirrorState.connected;
    final text = switch (status.state) {
      MirrorState.connected =>
        '${status.name ?? 'Mac'} over ${status.usb == true ? 'USB' : 'Wi-Fi'} · ${status.width}x${status.height}',
      MirrorState.pending => '${status.name ?? 'A Mac'} wants to share its screen',
      MirrorState.listening => 'Waiting for your Mac',
      MirrorState.stopped => 'Screen mirroring is off',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
      child: Row(
        children: [
          Icon(
            connected ? Icons.desktop_mac : Icons.desktop_access_disabled_outlined,
            size: 16,
            color: connected ? Colors.greenAccent : Colors.white54,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: connected ? Colors.white70 : Colors.white54, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
