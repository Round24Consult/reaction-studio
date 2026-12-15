import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:go_router/go_router.dart';

import '../../core/features.dart';
import '../../core/models/source_item.dart';
import '../../core/providers.dart';
import '../../core/services/device_engine.dart';
import '../../core/services/download_api.dart';
import '../../core/services/hybrid_downloader.dart';
import '../common/format.dart';

enum _Phase { input, resolving, ready, downloading, importing, done }

/// Paste a link from YouTube, TikTok, Instagram, Facebook or X. The iPhone downloads it
/// itself when it can and falls back to your download server.
class DownloaderScreen extends ConsumerStatefulWidget {
  const DownloaderScreen({super.key, this.initialUrl});

  final String? initialUrl;

  @override
  ConsumerState<DownloaderScreen> createState() => _DownloaderScreenState();
}

class _DownloaderScreenState extends ConsumerState<DownloaderScreen> {
  final _url = TextEditingController();
  _Phase _phase = _Phase.input;
  HybridResolve? _resolved;
  String? _quality;
  double _progress = 0;
  String _stage = '';
  String? _error;
  String? _note;
  SourceItem? _saved;
  DownloadRoute? _savedRoute;
  bool _savedToPhotos = false;
  DownloadCancel? _cancel;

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
    _cancel?.cancel();
    _url.dispose();
    super.dispose();
  }

  HybridDownloader get _downloader => ref.read(hybridDownloaderProvider);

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
      _note = null;
      _resolved = null;
    });
    try {
      final resolved = await _downloader.resolve(url);
      if (!mounted) return;
      final video = resolved.video;
      setState(() {
        _resolved = resolved;
        _quality = video.qualities.isEmpty ? 'best' : video.qualities.first.id;
        _note = resolved.deviceError == null
            ? null
            : "This iPhone couldn't read the link (${resolved.deviceError}), so your server will download it.";
        _phase = _Phase.ready;
      });
    } on DownloadApiException catch (e) {
      _fail(e.message, back: _Phase.input);
    } on DeviceEngineException catch (e) {
      _fail(e.message, back: _Phase.input);
    }
  }

  Future<void> _download() async {
    final resolved = _resolved;
    if (resolved == null) return;
    final cancel = DownloadCancel();
    _cancel = cancel;
    setState(() {
      _phase = _Phase.downloading;
      _error = null;
      _progress = 0;
      _stage = 'Starting';
    });
    try {
      final result = await _downloader.download(
        resolved.video,
        _quality ?? 'best',
        resolved.route,
        cancel: cancel,
        onProgress: (value, stage) {
          if (mounted) {
            setState(() {
              _progress = value;
              _stage = stage;
            });
          }
        },
      );
      if (cancel.isCancelled) return;
      setState(() => _phase = _Phase.importing);
      final video = resolved.video;
      final item = await ref.read(importerProvider).addFile(
        result.path,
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
        _savedRoute = result.route;
        if (result.deviceError != null) {
          _note = "This iPhone couldn't download it (${result.deviceError}), so your server did.";
        }
        _phase = _Phase.done;
      });
    } on DeviceEngineException catch (e) {
      if (!cancel.isCancelled) _fail(e.message, back: _Phase.ready);
    } on DownloadApiException catch (e) {
      if (!cancel.isCancelled) _fail(e.message, back: _Phase.ready);
    } on FormatException catch (e) {
      _fail(e.message, back: _Phase.ready);
    } on FileSystemException catch (e) {
      _fail('Could not save the file: ${e.message}', back: _Phase.ready);
    }
  }

  Future<void> _cancelDownload() async {
    await _cancel?.cancel();
    if (mounted) setState(() => _phase = _Phase.ready);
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
    if (!mounted) return;
    setState(() {
      _error = message;
      _phase = back;
    });
  }

  void _reset() {
    setState(() {
      _phase = _Phase.input;
      _resolved = null;
      _saved = null;
      _savedRoute = null;
      _savedToPhotos = false;
      _error = null;
      _note = null;
      _url.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final noRoute = !settings.hasServer && !(settings.downloadOnDevice && DeviceEngine.isAvailable);
    if (!ref.watch(featureFlagsProvider).on(AppFeature.sourceDownload)) {
      // Switched off in the admin dashboard, for example while this screen was open.
      return Scaffold(
        appBar: AppBar(title: const Text('Download a video')),
        body: const Center(child: Text('Downloading is turned off.', style: TextStyle(color: Colors.white60))),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Download a video')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (noRoute)
            Card(
              child: ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: const Text('Choose how to download'),
                subtitle: const Text('Turn on downloading on this iPhone or add your server in Settings.'),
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
          if (_resolved != null && _phase != _Phase.resolving) _videoCard(_resolved!),
        ],
      ),
    );
  }

  Widget _routeBadge(DownloadRoute route) {
    final onDevice = route == DownloadRoute.device;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: onDevice ? Colors.green.withValues(alpha: 0.18) : Colors.blue.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(onDevice ? Icons.phone_iphone : Icons.dns_outlined, size: 14),
          const SizedBox(width: 4),
          Text(onDevice ? 'On this iPhone' : 'Via your server', style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  Widget _videoCard(HybridResolve resolved) {
    final v = resolved.video;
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
                const SizedBox(height: 8),
                _routeBadge(_savedRoute ?? resolved.route),
                if (_note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_note!, style: const TextStyle(color: Colors.white60, fontSize: 12)),
                  ),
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
        return [
          LinearProgressIndicator(value: _progress > 0 ? _progress : null),
          const SizedBox(height: 8),
          Text('${_stage.isEmpty ? 'Downloading' : _stage}  ${(_progress * 100).round()}%'),
          TextButton(onPressed: _cancelDownload, child: const Text('Cancel')),
        ];
      case _Phase.importing:
        return const [
          LinearProgressIndicator(),
          SizedBox(height: 8),
          Text('Adding to your library...'),
        ];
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
