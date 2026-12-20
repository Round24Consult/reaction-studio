import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as path;
import 'package:reaction_composer/reaction_composer.dart';
import 'package:uuid/uuid.dart';

import '../../core/export_builder.dart';
import '../../core/models/effects.dart';
import '../../core/models/reaction_project.dart';
import '../../core/models/take_edit.dart';
import '../../core/services/app_paths.dart';
import '../common/format.dart';
import 'tool_panels.dart';

/// A null route result means cancel. A null cover means remove.
class CoverResult {
  const CoverResult(this.cover);
  final CoverSettings? cover;
}

class CoverEditor extends StatefulWidget {
  const CoverEditor({
    super.key,
    required this.project,
    required this.initialTime,
    required this.paths,
    required this.composer,
    required this.onCarousel,
  });

  final ReactionProject project;
  final double initialTime;
  final AppPaths paths;
  final ReactionComposer composer;
  final VoidCallback onCarousel;

  @override
  State<CoverEditor> createState() => _CoverEditorState();
}

class _CoverEditorState extends State<CoverEditor> {
  late final _project = widget.project;
  late final _clips = effectiveClips(_project.edit.clips, _project.cameraDuration);
  late final _end = math.max(0.0, outputDuration(_clips) - 0.04);
  late final _step = 1 / (_project.sourceIsImage ? 30 : exportFps(_project.sourceFps));
  late CoverSettings _draft = _project.edit.cover ?? CoverSettings(time: widget.initialTime);
  final _strip = List<Uint8List?>.filled(8, null);
  final _imports = <File>[];
  int _next = 0;
  bool _busy = false;
  bool _drawing = false;
  bool _style = false;
  bool _failed = false;
  Uint8List? _preview;
  CoverSettings? _drawn;
  double get _at => takeToOutput(_clips, _draft.time).clamp(0, _end);
  bool get _ready => !_busy && !_failed && _preview != null && _drawn == _draft;
  String _newFile() => path.join(widget.paths.projectDir(_project.id), 'cover-${const Uuid().v4()}.jpg');

  @override
  void initState() {
    super.initState();
    unawaited(_draw());
  }

  @override
  void dispose() {
    for (final file in _imports) {
      unawaited(_discard(file));
    }
    super.dispose();
  }

  static Future<void> _discard(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // A cancelled import may never have written the destination.
    }
  }

  Future<void> _render(CoverSettings settings, String out, {(int, int)? size}) async {
    final paths = widget.paths;
    final (request, at) = buildCoverRequest(
      project: _project.copyWith(edit: _project.edit.withCover(settings)),
      aspect: _project.aspect,
      spec: _project.layoutFor(_project.aspect),
      sourcePath: paths.abs(_project.sourceFile),
      cameraPath: paths.abs(_project.cameraFile),
      resolve: paths.abs,
      size: size,
    );
    await widget.composer.renderFrame(request, at, out);
  }

  // Keep one native preview request in flight. Scrubbing takes priority over
  // filling the filmstrip and only the newest selection can enable Save.
  Future<void> _draw() async {
    if (_drawing) return;
    _drawing = true;
    final size = previewSize(_project.aspect);
    try {
      while (mounted) {
        final main = _drawn != _draft && !_failed;
        if (!main && _next == _strip.length) break;
        final index = main ? -1 : _next++;
        final settings = main
            ? _draft
            : CoverSettings(time: outputToTake(_clips, _end * (index + 0.5) / _strip.length));
        final file = File(path.join(Directory.systemTemp.path, 'cover-${const Uuid().v4()}.jpg'));
        try {
          await _render(settings, file.path, size: main ? size : (size.$1 ~/ 8 * 2, size.$2 ~/ 8 * 2));
          final bytes = await file.readAsBytes();
          if (!mounted) return;
          if (!main) {
            setState(() => _strip[index] = bytes);
          } else if (settings == _draft) {
            setState(() {
              _preview = bytes;
              _drawn = settings;
            });
          }
        } catch (_) {
          if (mounted && main && _draft == settings) {
            setState(() => _failed = true);
          }
        } finally {
          await _discard(file);
        }
      }
    } finally {
      _drawing = false;
    }
  }

  void _edit(CoverSettings settings) {
    setState(() {
      _failed = false;
      _draft = settings;
    });
    unawaited(_draw());
  }

  void _select(double seconds) =>
      _edit(_draft.copyWith(time: outputToTake(_clips, seconds.clamp(0, _end)), useVideo: true));

  Future<void> _title() async {
    final value = await askText(context, title: 'Cover title', initial: _draft.title);
    if (!mounted || value == null) return;
    _style = value.trim().isNotEmpty;
    _edit(_draft.copyWith(title: value.trim()));
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _pick() async {
    setState(() => _busy = true);
    try {
      final photo = await ImagePicker().pickImage(source: ImageSource.gallery, requestFullMetadata: false);
      if (!mounted || photo == null) return;
      final file = File(_newFile());
      _imports.add(file);
      await widget.composer.importImage(photo.path, file.path);
      if (!mounted) {
        await _discard(file);
        return;
      }
      _style = false;
      _edit(_draft.copyWith(photoFile: widget.paths.rel(file.path)));
    } catch (_) {
      _message('Could not open this photo. Try another image.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (!_ready) return;
    setState(() => _busy = true);
    final file = File(_newFile());
    try {
      await file.writeAsBytes(_preview!, flush: true);
      if (!mounted) {
        await _discard(file);
        return;
      }
      _imports.removeWhere((f) => widget.paths.rel(f.path) == _draft.photoFile);
      Navigator.pop(context, CoverResult(_draft.copyWith(previewFile: widget.paths.rel(file.path))));
    } on FileSystemException {
      await _discard(file);
      if (mounted) setState(() => _busy = false);
      _message('Could not save the cover. Check your available storage.');
    }
  }

  Future<void> _photos() async {
    if (!_ready) return;
    final file = File(path.join(Directory.systemTemp.path, 'cover-${const Uuid().v4()}.jpg'));
    setState(() => _busy = true);
    try {
      if (!await Gal.hasPermission() && !await Gal.requestPermission()) {
        _message('Allow Photos access to save a copy.');
        return;
      }
      if (!mounted) return;
      await _render(_draft, file.path);
      await Gal.putImage(file.path);
      _message('Cover saved to Photos.');
    } catch (_) {
      _message('Could not save the cover to Photos.');
    } finally {
      await _discard(file);
      if (mounted) setState(() => _busy = false);
    }
  }

  String _timeLabel(double value) {
    final time = value.clamp(0.0, _end);
    final fraction = ((time * 100).floor() % 100).toString().padLeft(2, '0');
    return '${formatDuration(time)}.$fraction';
  }

  Widget _filmstrip() {
    final photo = _draft.photoFile != null;
    return Row(
      children: [
        Material(
          color: Colors.white10,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: _pick,
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 68,
              height: 68,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.add_photo_alternate_outlined, size: 23),
                  const SizedBox(height: 4),
                  Text(photo ? 'Replace' : 'Upload', style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              void move(Offset local) => _select(local.dx / width * _end);
              return Semantics(
                label: 'Cover frame',
                value: _timeLabel(_at),
                increasedValue: _timeLabel(_at + _step),
                decreasedValue: _timeLabel(_at - _step),
                onIncrease: () => _select(_at + _step),
                onDecrease: () => _select(_at - _step),
                child: GestureDetector(
                  key: const Key('cover-strip'),
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => move(d.localPosition),
                  onHorizontalDragStart: (d) => move(d.localPosition),
                  onHorizontalDragUpdate: (d) => move(d.localPosition),
                  child: SizedBox(
                    height: 78,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            height: 64,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final bytes in _strip)
                                  Expanded(
                                    child: bytes == null
                                        ? const ColoredBox(color: Colors.white10)
                                        : Image.memory(bytes, fit: BoxFit.cover),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (!photo)
                          Positioned(
                            left: (_end == 0 ? 0.0 : _at / _end) * (width - 6),
                            top: 0,
                            bottom: 0,
                            width: 6,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(4),
                                color: Colors.white,
                                boxShadow: const [BoxShadow(blurRadius: 5, color: Colors.black87)],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _titleControls() => Column(
    children: [
      Row(
        children: [
          ChoiceChip(
            label: const Text('Outline'),
            selected: !_draft.boxed,
            onSelected: (_) => _edit(_draft.copyWith(boxed: false)),
          ),
          const SizedBox(width: 6),
          ChoiceChip(
            label: const Text('Box'),
            selected: _draft.boxed,
            onSelected: (_) => _edit(_draft.copyWith(boxed: true)),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Remove title',
            onPressed: () {
              _style = false;
              _edit(_draft.copyWith(title: ''));
            },
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      ColorRow(
        colors: const [0xFFFFFF, 0xFFD60A, 0xFF3B30, 0x34C759, 0x0A84FF, 0xBE77FF, 0x000000],
        value: _draft.color,
        onChanged: (color) => _edit(_draft.copyWith(color: color)),
      ),
      SliderRow(
        icon: Icons.height,
        label: 'Position',
        value: _draft.cy,
        min: 0.08,
        max: 0.92,
        display: '${(_draft.cy * 100).round()}%',
        onChanged: (v) => _edit(_draft.copyWith(cy: v)),
      ),
      SliderRow(
        icon: Icons.format_size,
        label: 'Size',
        value: _draft.size,
        min: 0.045,
        max: 0.16,
        display: '${(_draft.size * 100).round()}%',
        onChanged: (v) => _edit(_draft.copyWith(size: v)),
      ),
    ],
  );

  Widget _action(IconData icon, String label, VoidCallback? tap, {bool active = false}) => Expanded(
    child: TextButton(
      onPressed: tap,
      style: TextButton.styleFrom(
        foregroundColor: active ? Theme.of(context).colorScheme.primary : Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 22),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final photo = _draft.photoFile != null;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        leading: const CloseButton(),
        title: const Text('Cover'),
        actions: [
          PopupMenuButton<String>(
            enabled: !_busy,
            onSelected: (value) {
              if (value == 'remove') {
                Navigator.pop(context, const CoverResult(null));
              } else {
                widget.onCarousel();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'carousel', child: Text('Save carousel to Photos')),
              if (_project.edit.cover != null) const PopupMenuItem(value: 'remove', child: Text('Remove cover')),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(onPressed: _ready ? _save : null, child: const Text('Save')),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: AbsorbPointer(
          absorbing: _busy,
          child: LayoutBuilder(
            builder: (context, box) => Column(
              children: [
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: _project.aspect.ratio,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_preview != null && !_failed)
                            Image.memory(
                              _preview!,
                              key: const Key('cover-preview'),
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                            ),
                          if (_failed)
                            Center(
                              child: TextButton(onPressed: () => _edit(_draft), child: const Text('Retry preview')),
                            )
                          else if (!_ready)
                            const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                        ],
                      ),
                    ),
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: box.maxHeight * 0.62, maxWidth: 660),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_style)
                          _titleControls()
                        else ...[
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (photo) ...[
                                TextButton(onPressed: () => _select(_at), child: const Text('Use video')),
                                TextButton.icon(
                                  onPressed: () => _edit(_draft.copyWith(fill: !_draft.fill)),
                                  icon: const Icon(Icons.aspect_ratio),
                                  label: Text(_draft.fill ? 'Fit photo' : 'Fill frame'),
                                ),
                              ] else ...[
                                IconButton(
                                  tooltip: 'Previous frame',
                                  onPressed: () => _select(_at - _step),
                                  icon: const Icon(Icons.skip_previous_rounded),
                                ),
                                Text(
                                  '${_timeLabel(_at)} / ${formatDuration(outputDuration(_clips))}',
                                  style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                                ),
                                IconButton(
                                  tooltip: 'Next frame',
                                  onPressed: () => _select(_at + _step),
                                  icon: const Icon(Icons.skip_next_rounded),
                                ),
                              ],
                            ],
                          ),
                          _filmstrip(),
                          const SizedBox(height: 6),
                          Text(
                            photo ? 'Slide to switch back to a video frame' : 'Slide to choose a frame',
                            style: const TextStyle(color: Colors.white70, fontSize: 12),
                          ),
                        ],
                        const SizedBox(height: 6),
                        const Divider(height: 1),
                        Row(
                          children: [
                            _action(Icons.movie_outlined, 'Frame', () {
                              _style = false;
                              _select(_at);
                            }, active: !_style && !photo),
                            _action(Icons.title, _draft.title.isEmpty ? 'Text' : 'Edit text', _title),
                            _action(
                              Icons.palette_outlined,
                              'Style',
                              _draft.title.isEmpty ? null : () => setState(() => _style = !_style),
                              active: _style,
                            ),
                            _action(Icons.download_outlined, 'To Photos', _ready ? _photos : null),
                          ],
                        ),
                        const Text(
                          'Saved separately. Your video starts as before.',
                          style: TextStyle(color: Colors.white60, fontSize: 11),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
