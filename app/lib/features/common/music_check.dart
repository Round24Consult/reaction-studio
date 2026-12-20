import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reaction_composer/reaction_composer.dart';

import '../../core/ai/acrcloud_client.dart';
import '../../core/ai/ai_errors.dart';
import '../../core/ai/ai_providers.dart';
import '../../core/ai/ai_services.dart';
import '../../core/providers.dart';
import '../settings/ai_services_section.dart';
import 'format.dart';

/// In Publish the mix already exists. In Review render the current edit to
/// temporary audio so the user never has to export the video to check music.
class MusicCheck extends ConsumerStatefulWidget {
  const MusicCheck({super.key, required this.duration, this.path, this.request, this.onSeek})
    : assert((path == null) != (request == null));

  final double duration;
  final String? path;
  final ExportRequest? request;
  final ValueChanged<double>? onSeek;

  @override
  ConsumerState<MusicCheck> createState() => _MusicCheckState();
}

class _MusicCheckState extends ConsumerState<MusicCheck> {
  String? _progress;
  bool _cancel = false;

  Future<void> _scan() async {
    final stored = await requireAiKey(context, ref, AiService.acrCloud, feature: 'Identify music');
    if (stored == null || !mounted) return;
    final creds = AcrCredentials.parse(stored);
    final samples = musicSamples(widget.duration);
    if (creds == null || samples.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Check your ACRCloud project and video duration.')));
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Identify music?'),
        content: Text(
          'Send ${samples.length} audio samples of up to 10 seconds each to ACRCloud. This uses your project quota and may cost money. Melody results depend on your project settings.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Check music')),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final composer = ref.read(composerProvider);
    final client = ref.read(acrCloudProvider);
    final found = <MusicMatch>[];
    _cancel = false;
    setState(() => _progress = 'Preparing…');
    Directory? dir;
    String? error;
    var checked = 0;
    try {
      dir = await Directory.systemTemp.createTemp('music-check');
      final path = widget.path ?? '${dir.path}/mix.m4a';
      if (widget.request != null) {
        await composer.renderAudio(widget.request!, path);
      }
      for (final sample in samples) {
        if (!mounted || _cancel) return;
        setState(() => _progress = 'Checking ${checked + 1}/${samples.length}');
        final file = '${dir.path}/sample.m4a';
        await composer.extractAudioRange(path, file, sample.start, sample.length);
        if (!mounted || _cancel) return;
        found.addAll(await client.identifyAll(creds, file, at: sample.start));
        checked++;
      }
    } on AiException catch (e) {
      error = e.message;
    } on PlatformException catch (e) {
      error = e.message ?? 'Could not read the audio.';
    } on FileSystemException {
      error = 'Could not prepare the audio. Check free space.';
    } catch (_) {
      error = 'Could not finish checking the audio.';
    } finally {
      if (dir != null) {
        await dir.delete(recursive: true).catchError((_) => dir!);
      }
      if (mounted) setState(() => _progress = null);
    }
    if (!mounted || _cancel) return;
    final seek = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          error != null
              ? 'Incomplete music check'
              : found.isEmpty
              ? 'No matches returned'
              : 'Possible matches',
        ),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$checked of ${samples.length} samples checked. Times mark the start of each sample.'),
            if (error != null) Text(error, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            for (final m in found)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(m.title),
                subtitle: Text(
                  [
                    '${formatDuration(m.at)} · ${m.melody ? "Possible melody" : "Recording"}',
                    if (m.artists.isNotEmpty) m.artists,
                  ].join('\n'),
                ),
                trailing: widget.onSeek == null ? null : const Icon(Icons.chevron_right),
                onTap: widget.onSeek == null ? null : () => Navigator.pop(ctx, m.at),
              ),
            const SizedBox(height: 10),
            const Text(
              'Samples can miss songs or suggest a different performance. Check your rights before posting. This cannot predict a YouTube claim.',
            ),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
      ),
    );
    if (mounted && seek != null) widget.onSeek?.call(seek);
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: _progress == null
        ? _scan
        : _cancel
        ? null
        : () => setState(() {
            _cancel = true;
            _progress = 'Stopping…';
          }),
    icon: Icon(_progress == null ? Icons.music_note_outlined : Icons.stop_circle_outlined, size: 18),
    label: Text(_progress ?? 'Check music'),
  );
}
