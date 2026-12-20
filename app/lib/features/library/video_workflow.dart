import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import '../../core/features.dart';
import '../../core/providers.dart';
import '../../core/services/video_import.dart';
import '../common/format.dart';

class VideoWorkflow extends ConsumerStatefulWidget {
  const VideoWorkflow({super.key, this.tutorial = false});
  final bool tutorial;

  @override
  ConsumerState<VideoWorkflow> createState() => _VideoWorkflowState();
}

class _VideoWorkflowState extends ConsumerState<VideoWorkflow> {
  static const _channel = MethodChannel('reaction_studio/phone_screen');
  Timer? _poll;
  int _generation = 0;
  String _state = 'idle', _pending = '', _error = '';
  bool _available = false, _busy = false, _face = false;
  bool get _active => _state != 'idle' && _state != 'ready';
  bool get _ready => _state == 'ready';

  @override
  void initState() {
    super.initState();
    if (widget.tutorial) _capture('status');
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _capture(String action) async {
    if (_busy) return;
    _poll?.cancel();
    final generation = ++_generation;
    if (action != 'status') setState(() => _busy = true);
    try {
      final data = await _channel.invokeMapMethod<String, dynamic>(action);
      if (!mounted || generation != _generation || data == null) return;
      setState(() {
        _state = data['state'] as String;
        _available = data['available'] == true;
        _pending = data['path'] as String? ?? '';
        _error = data['message'] as String? ?? '';
      });
    } on MissingPluginException {
      // Earlier iOS versions use Control Center and Photos.
      if (mounted) {
        setState(() {
          _available = false;
          _state = 'idle';
        });
      }
    } on PlatformException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.message ?? 'Could not access screen recording.',
        );
      }
    } finally {
      if (mounted && generation == _generation) {
        if (action != 'status') setState(() => _busy = false);
        if (_active) {
          _poll = Timer(
            const Duration(milliseconds: 650),
            () => _capture('status'),
          );
        }
      }
    }
  }

  Future<void> _discard() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard this recording?'),
        content: const Text(
          'This take has not been saved to your library yet.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Keep'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await _capture('clear');
  }

  Future<void> _import({
    bool photos = false,
    String? path,
    String? title,
    bool recording = false,
  }) async {
    if (_busy || _active) return;
    ++_generation;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      if (path == null) {
        final picked = photos
            ? await ImagePicker().pickVideo(source: ImageSource.gallery)
            : await openFile(
                acceptedTypeGroups: const [
                  XTypeGroup(
                    label: 'Videos',
                    extensions: ['mp4', 'mov', 'm4v'],
                    uniformTypeIdentifiers: ['public.movie'],
                  ),
                ],
              );
        if (picked == null || !mounted) return;
        path = picked.path;
        title = p.basenameWithoutExtension(picked.name);
      }
      final library = ref.read(libraryProvider.notifier);
      final id =
          await VideoImport(
            ref.read(appPathsProvider),
            ref.read(composerProvider),
          ).save(
            path,
            title: title ?? 'Phone tutorial',
            saveProject: library.upsertProject,
            saveForFaceCamera: _face ? library.addSource : null,
          );
      if (recording) {
        try {
          await _channel.invokeMethod<void>('clear');
        } on PlatformException {
          // The saved project is independent of the pending recording.
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Saved. A temporary copy remains in Phone tutorial.',
                ),
              ),
            );
          }
        }
      }
      if (mounted) {
        context.pushReplacement(_face ? '/studio/$id' : '/export/$id');
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on FileSystemException {
      if (mounted) {
        setState(
          () => _error = 'Check free space and make sure the file is downloaded to this phone. Then try again.',
        );
      }
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _error = e.message ?? 'Could not open this video.');
      }
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = 'Could not save this video. Check access and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = ref.watch(featureFlagsProvider).on;
    final sources = ref
        .watch(libraryProvider)
        .value
        ?.sources
        .where((s) => !s.isImage);
    final tutorial = widget.tutorial;
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    return PopScope(
      canPop: !_busy && !_active,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tutorial ? 'Phone tutorial' : 'Edit video'),
          automaticallyImplyLeading: !_active && !_busy,
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Text(
                    _error,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              if (tutorial) ...[
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Icon(
                          _active
                              ? Icons.fiber_manual_record
                              : Icons.phone_iphone,
                          color: _active ? Colors.redAccent : accent,
                          size: 32,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(switch (_state) {
                        'choosing' => 'Confirm in the iPhone picker',
                        'starting' => 'Starting recording…',
                        'recording' => 'Recording your screen',
                        'finishing' => 'Saving your recording…',
                        'ready' => 'Your recording is ready',
                        _ =>
                          _available
                              ? 'Record this iPhone'
                              : 'Record with Control Center',
                      }, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 8),
                      Text(
                        _ready
                            ? 'Trim the start and end before sharing. Check the clip for private information.'
                            : _active
                            ? 'Switch to the app you want to show. Stop from the iOS indicator or return here to finish.'
                            : _available
                            ? 'Hide notifications and passwords. Choose microphone audio in the iPhone picker. Wait for recording to start, then switch apps.'
                            : 'Hide notifications and passwords. Open Control Center, hold Screen Recording to choose your microphone, then start. Stop from the red indicator and import the saved video from Photos.',
                      ),
                      if (!_ready && !_active && _available) ...[
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: _busy ? null : () => _capture('start'),
                          icon: const Icon(Icons.radio_button_checked),
                          label: const Text('Record screen'),
                        ),
                      ],
                      if (_state == 'recording' || _state == 'starting') ...[
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: _busy ? null : () => _capture('stop'),
                          icon: const Icon(Icons.stop),
                          label: const Text('Stop recording'),
                        ),
                      ],
                    ],
                  ),
                ),
                if (!_active)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Add face camera after recording'),
                    subtitle: const Text(
                      'Record yourself while the tutorial plays. Move your camera bubble away from the text. Headphones help prevent echo.',
                    ),
                    value: _face,
                    onChanged: _busy ? null : (v) => setState(() => _face = v),
                  ),
                if (_ready) ...[
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _import(path: _pending, recording: true),
                    child: Text(_face ? 'Open face camera' : 'Edit recording'),
                  ),
                  TextButton(
                    onPressed: _busy ? null : _discard,
                    child: const Text('Discard recording'),
                  ),
                ],
              ] else ...[
                Text(
                  'Start with a finished clip',
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Edit a copy, add captions or a cover, then export and share. Your original stays untouched.',
                ),
              ],
              if (!_active && !_ready) ...[
                const SizedBox(height: 22),
                if (tutorial)
                  Text('Already recorded?', style: theme.textTheme.titleMedium),
                if (on(AppFeature.sourcePhotos))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.photo_library_outlined),
                    title: const Text('Choose from Photos'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _busy ? null : () => _import(photos: true),
                  ),
                if (on(AppFeature.sourceFiles))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder_outlined),
                    title: const Text('Choose from Files'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _busy ? null : () => _import(),
                  ),
                if (!tutorial && sources != null && sources.isNotEmpty) ...[
                  const Divider(),
                  Text('From your library', style: theme.textTheme.titleMedium),
                  for (final s in sources)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.movie_outlined),
                      title: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(formatDuration(s.duration)),
                      onTap: _busy
                          ? null
                          : () => _import(
                              path: ref.read(appPathsProvider).abs(s.file),
                              title: s.title,
                            ),
                    ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
