import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../../core/export_builder.dart';
import '../../core/models/export_preset.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/reaction_project.dart';
import '../../core/providers.dart';
import '../../core/timeline.dart';
import '../common/aspect_selector.dart';
import '../common/fit_fill_view.dart';
import '../common/format.dart';
import '../common/layout_picker.dart';
import '../studio/widgets/reaction_canvas.dart';
import 'preview_sync.dart';
import 'result_screen.dart';

class ExportScreen extends ConsumerStatefulWidget {
  const ExportScreen({super.key, required this.projectId});

  final String projectId;

  @override
  ConsumerState<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends ConsumerState<ExportScreen> {
  ReactionProject? _project;
  VideoPlayerController? _src;
  VideoPlayerController? _cam;
  PreviewSync? _sync;
  late AspectPreset _aspect;
  late LayoutSpec _spec;
  String? _error;

  bool _exporting = false;
  double _progress = 0;
  String? _jobId;
  Timer? _saveDebounce;
  late final LibraryNotifier _library;

  @override
  void initState() {
    super.initState();
    _library = ref.read(libraryProvider.notifier);
    _init();
  }

  Future<void> _init() async {
    try {
      final library = await ref.read(libraryProvider.future);
      final project = library.project(widget.projectId);
      if (project == null) throw StateError('This reaction was deleted.');
      final paths = ref.read(appPathsProvider);
      // A photo source needs no player and no syncing: it is on screen the whole time.
      final src = project.sourceIsImage
          ? null
          : VideoPlayerController.file(
              File(paths.abs(project.sourceFile)),
              videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
            );
      final cam = VideoPlayerController.file(
        File(paths.abs(project.cameraFile)),
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      await Future.wait([if (src != null) src.initialize(), cam.initialize()]);
      await src?.setVolume(project.sourceVolume);
      await cam.setVolume(project.micVolume);
      if (!mounted) {
        await src?.dispose();
        await cam.dispose();
        return;
      }
      final sync = src == null
          ? null
          : (PreviewSync(camera: cam, source: src, segments: _segmentsFor(project))..start());
      setState(() {
        _project = project;
        _aspect = project.aspect;
        _spec = project.layoutFor(project.aspect);
        _src = src;
        _cam = cam;
        _sync = sync;
      });
    } catch (e) {
      setState(() => _error = e is StateError ? e.message : e.toString());
    }
  }

  List<Segment> _segmentsFor(ReactionProject project) => buildSegments(
    project.events,
    cameraDuration: project.cameraDuration,
    sourceDuration: project.sourceDuration,
    offset: project.syncOffset,
  );

  @override
  void dispose() {
    _saveDebounce?.cancel();
    final project = _project;
    if (project != null) {
      // Keep the last layout and mix even if the screen closes without exporting.
      _library.upsertProject(project.withLayout(_aspect, _spec));
    }
    _sync?.stop();
    _src?.dispose();
    _cam?.dispose();
    super.dispose();
  }

  void _update(ReactionProject next, {bool resync = false}) {
    setState(() => _project = next);
    if (resync) _sync?.segments = _segmentsFor(next);
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 600), () {
      _library.upsertProject(next.withLayout(_aspect, _spec));
    });
  }

  void _setSpec(LayoutSpec spec) {
    setState(() => _spec = spec);
    _update(_project!.withLayout(_aspect, spec));
  }

  void _setAspect(AspectPreset a) {
    final project = _project!.withLayout(_aspect, _spec);
    setState(() {
      _aspect = a;
      _spec = project.layoutFor(a);
    });
    _update(project.copyWith(aspect: a));
  }

  Future<void> _togglePlay() async {
    final cam = _cam!;
    if (cam.value.isPlaying) {
      await cam.pause();
    } else {
      if (cam.value.isCompleted || cam.value.position >= cam.value.duration) {
        await cam.seekTo(Duration.zero);
      }
      await cam.play();
    }
    await _sync?.resync();
    setState(() {});
  }

  Future<void> _export() async {
    final project = _project!.withLayout(_aspect, _spec);
    final paths = ref.read(appPathsProvider);
    final composer = ref.read(composerProvider);
    await _cam?.pause();
    await _src?.pause();
    final jobId = const Uuid().v4();
    final stamp = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final out = p.join(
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
    final sub = composer.progressFor(jobId).listen((v) {
      if (mounted) setState(() => _progress = v);
    });
    try {
      final path = await composer.exportVideo(jobId, request);
      final record = ExportRecord(file: paths.rel(path), aspect: _aspect, createdAt: DateTime.now());
      final next = project.copyWith(exports: [record, ...project.exports]);
      setState(() => _project = next);
      await _library.upsertProject(next);
      if (mounted) {
        context.push(
          '/player',
          extra: PlayerArgs(path: path, title: '${project.sourceTitle} (${_aspect.label})'),
        );
      }
    } on PlatformException catch (e) {
      if (e.code != 'cancelled' && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message ?? 'Export failed.')),
        );
      }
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

  @override
  Widget build(BuildContext context) {
    final project = _project;
    return Scaffold(
      appBar: AppBar(
        title: Text(project?.sourceTitle ?? 'Export', overflow: TextOverflow.ellipsis),
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
          : project == null
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                _body(project),
                if (_exporting) _ExportOverlay(
                  progress: _progress,
                  onCancel: () {
                    final id = _jobId;
                    if (id != null) ref.read(composerProvider).cancelExport(id);
                  },
                ),
              ],
            ),
    );
  }

  Widget _body(ReactionProject project) {
    final src = _src;
    final cam = _cam!;
    final paths = ref.read(appPathsProvider);
    return Column(
      children: [
        const SizedBox(height: 4),
        AspectChips(value: _aspect, onChanged: _setAspect),
        Expanded(
          flex: 6,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Center(
              child: ReactionCanvas(
                spec: _spec,
                aspect: _aspect,
                sourceAspect: project.sourceAspect,
                onSpecChanged: _setSpec,
                sourceBuilder: (context, fill) => src == null
                    ? FitFillView(
                        contentSize: Size(
                          project.sourceWidth.toDouble(),
                          project.sourceHeight.toDouble(),
                        ),
                        fill: fill,
                        builder: (_) =>
                            Image.file(File(paths.abs(project.sourceFile)), fit: BoxFit.fill),
                      )
                    : FitFillView(
                        contentSize: src.value.size,
                        fill: fill,
                        builder: (_) => VideoPlayer(src),
                      ),
                cameraBuilder: (context, fill, mirror) => FitFillView(
                  contentSize: cam.value.size,
                  fill: fill,
                  mirror: mirror,
                  builder: (_) => VideoPlayer(cam),
                ),
              ),
            ),
          ),
        ),
        _Transport(camera: cam, onToggle: _togglePlay, onSeek: (d) async {
          await cam.seekTo(d);
          await _sync?.resync();
        }),
        Expanded(
          flex: 5,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              LayoutPicker(value: _spec.type, onChanged: (t) => _setSpec(_spec.copyWith(type: t))),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilterChip(
                    label: const Text('Fill video'),
                    selected: _spec.sourceFill,
                    onSelected: (v) => _setSpec(_spec.copyWith(sourceFill: v)),
                  ),
                  FilterChip(
                    label: const Text('Fill camera'),
                    selected: _spec.cameraFill,
                    onSelected: (v) => _setSpec(_spec.copyWith(cameraFill: v)),
                  ),
                  FilterChip(
                    label: const Text('Mirror camera'),
                    selected: _spec.mirrorCamera,
                    onSelected: (v) => _setSpec(_spec.copyWith(mirrorCamera: v)),
                  ),
                  if (_spec.type != LayoutType.cameraOnly)
                    ActionChip(
                      avatar: const Icon(Icons.swap_vert, size: 18),
                      label: const Text('Swap'),
                      onPressed: () => _setSpec(_spec.copyWith(swap: !_spec.swap)),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (src != null)
                _SliderRow(
                  icon: Icons.movie_outlined,
                  label: 'Video',
                  value: project.sourceVolume,
                  display: '${(project.sourceVolume * 100).round()}%',
                  onChanged: (v) {
                    src.setVolume(v);
                    _update(project.copyWith(sourceVolume: v));
                  },
                ),
              _SliderRow(
                icon: Icons.mic_none,
                label: 'Your mic',
                value: project.micVolume,
                display: '${(project.micVolume * 100).round()}%',
                onChanged: (v) {
                  cam.setVolume(v);
                  _update(project.copyWith(micVolume: v));
                },
              ),
              if (src != null) ...[
                _SliderRow(
                  icon: Icons.sync,
                  label: 'Sync',
                  value: project.syncOffset,
                  min: -1,
                  max: 1,
                  divisions: 40,
                  display: '${project.syncOffset >= 0 ? '+' : ''}${project.syncOffset.toStringAsFixed(2)}s',
                  onChanged: (v) => _update(project.copyWith(syncOffset: v), resync: true),
                ),
                const Padding(
                  padding: EdgeInsets.only(left: 40, bottom: 8),
                  child: Text(
                    'If your reactions look early or late, slide right to play the video later.',
                    style: TextStyle(fontSize: 12, color: Colors.white54),
                  ),
                ),
              ],
              FilledButton.icon(
                onPressed: _exporting ? null : _export,
                icon: const Icon(Icons.ios_share),
                label: Text('Export ${_aspect.label}  ·  ${_aspect.sizeLabel}'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _aspect.platforms,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: Colors.white54),
                ),
              ),
              if (project.exports.isNotEmpty) ...[
                const SizedBox(height: 20),
                const Text('Exports', style: TextStyle(fontWeight: FontWeight.w600)),
                for (final e in project.exports)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.play_circle_outline),
                    title: Text('${e.aspect.label}  ·  ${e.aspect.sizeLabel}'),
                    subtitle: Text(formatDate(e.createdAt)),
                    onTap: () => context.push(
                      '/player',
                      extra: PlayerArgs(
                        path: ref.read(appPathsProvider).abs(e.file),
                        title: '${project.sourceTitle} (${e.aspect.label})',
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport({required this.camera, required this.onToggle, required this.onSeek});

  final VideoPlayerController camera;
  final VoidCallback onToggle;
  final ValueChanged<Duration> onSeek;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: camera,
      builder: (context, v, _) {
        final total = v.duration.inMilliseconds / 1000;
        final pos = (v.position.inMilliseconds / 1000).clamp(0.0, total > 0 ? total : 0.0).toDouble();
        return Row(
          children: [
            IconButton(
              icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
              tooltip: v.isPlaying ? 'Pause preview' : 'Play preview',
              onPressed: onToggle,
            ),
            Expanded(
              child: Slider(
                value: total > 0 ? pos : 0,
                max: total > 0 ? total : 1,
                onChanged: total > 0 ? (s) => onSeek(Duration(milliseconds: (s * 1000).round())) : null,
              ),
            ),
            Text(
              '${formatDuration(pos)} / ${formatDuration(total)}',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
            const SizedBox(width: 12),
          ],
        );
      },
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.display,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
  });

  final IconData icon;
  final String label;
  final double value;
  final String display;
  final ValueChanged<double> onChanged;
  final double min;
  final double max;
  final int? divisions;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: Colors.white70),
        const SizedBox(width: 8),
        SizedBox(width: 92, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 56,
          child: Text(display, textAlign: TextAlign.right, style: const TextStyle(fontSize: 12)),
        ),
      ],
    );
  }
}

class _ExportOverlay extends StatelessWidget {
  const _ExportOverlay({required this.progress, required this.onCancel});

  final double progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black87,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 96,
                height: 96,
                child: CircularProgressIndicator(
                  value: progress > 0 ? progress : null,
                  strokeWidth: 6,
                ),
              ),
              const SizedBox(height: 20),
              Text('Exporting ${(progress * 100).round()}%', style: const TextStyle(fontSize: 18)),
              const SizedBox(height: 8),
              const Text(
                'Keep the app open until it finishes.',
                style: TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 20),
              OutlinedButton(onPressed: onCancel, child: const Text('Cancel')),
            ],
          ),
        ),
      ),
    );
  }
}
