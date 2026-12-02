import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/models/source_item.dart';
import '../../core/providers.dart';
import '../../core/services/download_api.dart';
import '../common/format.dart';

enum _Phase { input, resolving, ready, downloading, transferring, importing, done }

/// Paste a link from YouTube, TikTok, Instagram, Facebook or X; the Mac server downloads it
/// and the app copies it into the library.
class DownloaderScreen extends ConsumerStatefulWidget {
  const DownloaderScreen({super.key, this.initialUrl});

  final String? initialUrl;

  @override
  ConsumerState<DownloaderScreen> createState() => _DownloaderScreenState();
}

class _DownloaderScreenState extends ConsumerState<DownloaderScreen> {
  final _url = TextEditingController();
  _Phase _phase = _Phase.input;
  ResolvedVideo? _video;
  String? _quality;
  JobStatus? _job;
  String? _jobId;
  double _transfer = 0;
  String? _error;
  SourceItem? _saved;
  bool _savedToPhotos = false;
  Timer? _poll;
  CancelToken? _cancel;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialUrl != null && widget.initialUrl!.isNotEmpty) {
      _url.text = widget.initialUrl!;
      WidgetsBinding.instance.addPostFrameCallback((_) => _resolve());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _cancel?.cancel();
    _url.dispose();
    super.dispose();
  }

  DownloadApi get _api => ref.read(downloadApiProvider);

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) return;
    final match = RegExp(r'https?://\S+').firstMatch(text);
    _url.text = match?.group(0) ?? text;
    await _resolve();
  }

  Future<void> _resolve() async {
    final url = _url.text.trim();
    if (url.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _phase = _Phase.resolving;
      _error = null;
      _video = null;
    });
    try {
      final video = await _api.resolve(url);
      if (!mounted) return;
      setState(() {
        _video = video;
        _quality = video.qualities.isEmpty ? 'best' : video.qualities.first.id;
        _phase = _Phase.ready;
      });
    } on DownloadApiException catch (e) {
      _fail(e.message, back: _Phase.input);
    }
  }

  Future<void> _download() async {
    final video = _video;
    if (video == null) return;
    _cancelled = false;
    setState(() {
      _phase = _Phase.downloading;
      _error = null;
      _job = null;
    });
    try {
      final jobId = await _api.startDownload(video.url, _quality ?? 'best');
      _jobId = jobId;
      if (_cancelled) {
        unawaited(_api.delete(jobId).catchError((_) {}));
        return;
      }
      final done = Completer<JobStatus>();
      _poll = Timer.periodic(const Duration(milliseconds: 800), (_) async {
        if (done.isCompleted) return;
        try {
          final s = await _api.status(jobId);
          if (!mounted) return;
          setState(() => _job = s);
          if (s.state == JobState.done || s.state == JobState.error) done.complete(s);
        } on DownloadApiException catch (e) {
          if (!done.isCompleted) done.completeError(e);
        }
      });
      final status = await done.future;
      _poll?.cancel();
      if (_cancelled) return;
      if (status.state == JobState.error) {
        _fail(status.error ?? 'The download failed.', back: _Phase.ready);
        return;
      }

      setState(() {
        _phase = _Phase.transferring;
        _transfer = 0;
      });
      final tmp = p.join((await getTemporaryDirectory()).path, '$jobId.mp4');
      _cancel = CancelToken();
      await _api.fetchFile(
        jobId,
        tmp,
        cancelToken: _cancel,
        onProgress: (got, total) {
          if (total > 0 && mounted) setState(() => _transfer = got / total);
        },
      );
      unawaited(_api.delete(jobId).catchError((_) {}));

      setState(() => _phase = _Phase.importing);
      final item = await ref.read(importerProvider).addFile(
        tmp,
        title: video.title,
        origin: 'download',
        move: true,
        url: video.url,
        platform: video.platform,
      );
      await ref.read(libraryProvider.notifier).addSource(item);
      if (!mounted) return;
      setState(() {
        _saved = item;
        _phase = _Phase.done;
      });
    } on DownloadApiException catch (e) {
      if (!_cancelled) _fail(e.message, back: _Phase.ready);
    } on FormatException catch (e) {
      _fail(e.message, back: _Phase.ready);
    } on FileSystemException catch (e) {
      _fail('Could not save the file: ${e.message}', back: _Phase.ready);
    }
  }

  void _cancelDownload() {
    _cancelled = true;
    _poll?.cancel();
    _cancel?.cancel();
    final id = _jobId ?? _job?.id;
    if (id != null) unawaited(_api.delete(id).catchError((_) {}));
    setState(() => _phase = _Phase.ready);
  }

  Future<void> _saveToPhotos() async {
    final item = _saved;
    if (item == null) return;
    try {
      if (!await Gal.hasPermission() && !await Gal.requestPermission()) return;
      await Gal.putVideo(ref.read(appPathsProvider).abs(item.file));
      setState(() => _savedToPhotos = true);
    } on GalException catch (e) {
      _fail(e.type.message, back: _phase);
    }
  }

  void _fail(String message, {required _Phase back}) {
    _poll?.cancel();
    if (!mounted) return;
    setState(() {
      _error = message;
      _phase = back;
    });
  }

  void _reset() {
    setState(() {
      _phase = _Phase.input;
      _video = null;
      _job = null;
      _saved = null;
      _savedToPhotos = false;
      _error = null;
      _url.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Download a video')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!settings.hasServer)
            Card(
              child: ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: const Text('Connect the download server'),
                subtitle: const Text('Downloads run on your Mac. Add its address in Settings.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings'),
              ),
            ),
          TextField(
            controller: _url,
            enabled: _phase == _Phase.input || _phase == _Phase.ready,
            keyboardType: TextInputType.url,
            autocorrect: false,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _resolve(),
            decoration: InputDecoration(
              hintText: 'Paste a YouTube, TikTok, Instagram, Facebook or X link',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: const Icon(Icons.content_paste),
                tooltip: 'Paste',
                onPressed: _phase == _Phase.input || _phase == _Phase.ready ? _paste : null,
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_phase == _Phase.input)
            FilledButton(
              onPressed: _resolve,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              child: const Text('Find video'),
            ),
          if (_phase == _Phase.resolving)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (_video != null && _phase != _Phase.resolving) _videoCard(_video!),
        ],
      ),
    );
  }

  Widget _videoCard(ResolvedVideo v) {
    final meta = [
      v.platform,
      if (v.isShort) 'Short',
      if (v.duration != null) formatDuration(v.duration!),
      if (v.uploader != null) v.uploader!,
    ].join('  ·  ');
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (v.thumbnail != null)
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(
                color: Colors.black,
                child: Image.network(
                  v.thumbnail!,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const Icon(Icons.movie_outlined, size: 48),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(v.title, style: Theme.of(context).textTheme.titleMedium, maxLines: 3),
                const SizedBox(height: 4),
                Text(meta, style: const TextStyle(color: Colors.white60, fontSize: 13)),
                const SizedBox(height: 16),
                ..._actions(v),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _actions(ResolvedVideo v) {
    switch (_phase) {
      case _Phase.ready:
        return [
          Wrap(
            spacing: 8,
            children: [
              for (final q in v.qualities)
                ChoiceChip(
                  label: Text(q.label),
                  selected: _quality == q.id,
                  onSelected: (_) => setState(() => _quality = q.id),
                ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _download,
            icon: const Icon(Icons.download),
            label: const Text('Download'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          ),
        ];
      case _Phase.downloading:
        final job = _job;
        return [
          LinearProgressIndicator(value: (job == null || job.progress == 0) ? null : job.progress),
          const SizedBox(height: 8),
          Text(
            job == null
                ? 'Starting...'
                : '${job.stage.isEmpty ? 'Downloading' : job.stage}  ${(job.progress * 100).round()}%',
          ),
          TextButton(onPressed: _cancelDownload, child: const Text('Cancel')),
        ];
      case _Phase.transferring:
        return [
          LinearProgressIndicator(value: _transfer > 0 ? _transfer : null),
          const SizedBox(height: 8),
          Text('Copying to your iPhone  ${(_transfer * 100).round()}%'),
          TextButton(onPressed: _cancelDownload, child: const Text('Cancel')),
        ];
      case _Phase.importing:
        return [const LinearProgressIndicator(), const SizedBox(height: 8), const Text('Adding to your library...')];
      case _Phase.done:
        final item = _saved!;
        return [
          const Row(
            children: [
              Icon(Icons.check_circle, color: Colors.greenAccent),
              SizedBox(width: 8),
              Text('Saved to your library'),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => context.pushReplacement('/studio/${item.id}'),
            icon: const Icon(Icons.fiber_manual_record),
            label: const Text('React to this'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _savedToPhotos ? null : _saveToPhotos,
                  icon: Icon(_savedToPhotos ? Icons.check : Icons.photo_library_outlined),
                  label: Text(_savedToPhotos ? 'In Photos' : 'Save to Photos'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(onPressed: _reset, child: const Text('Another link')),
              ),
            ],
          ),
        ];
      case _Phase.input:
      case _Phase.resolving:
        return const [];
    }
  }
}
