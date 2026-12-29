import 'dart:io';

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:file_selector/file_selector.dart' as files;
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../publish/publish_sheet.dart';

class PlayerArgs {
  const PlayerArgs({
    required this.path,
    required this.title,
    this.transcript = '',
    this.coverPath,
    this.coverAtMs,
    this.projectId,
  });

  final String path;
  final String title;

  /// What you said in the take, for writing the post.
  final String transcript;

  /// The cover picture made with this export, and where its frame is in the video.
  final String? coverPath;
  final int? coverAtMs;

  /// The reaction the video came from.
  final String? projectId;
}

/// Plays a finished video with Save to Photos, Share and Publish.
class ResultScreen extends StatefulWidget {
  const ResultScreen({super.key, required this.args});

  final PlayerArgs args;

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen> {
  late final VideoPlayerController _player;
  bool _ready = false;
  bool _saved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _player = VideoPlayerController.file(File(widget.args.path));
    _player.initialize().then((_) {
      if (!mounted) return;
      setState(() => _ready = true);
      _player
        ..setLooping(true)
        ..play();
    }).catchError((Object e) {
      if (mounted) setState(() => _error = 'Could not play this file: $e');
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    try {
      if (Platform.isMacOS) {
        final target = await files.getSaveLocation(suggestedName: 'Reaction Studio.mp4');
        if (target == null) return;
        if (target.path != widget.args.path) await File(widget.args.path).copy(target.path);
        if (!mounted) return;
        setState(() => _saved = true);
        _snack('Video saved.');
        return;
      }
      if (!await Gal.hasPermission()) {
        if (!await Gal.requestPermission()) {
          _snack('Allow adding to Photos in Settings > Reaction Studio > Photos.');
          return;
        }
      }
      await Gal.putVideo(widget.args.path);
      if (!mounted) return;
      setState(() => _saved = true);
      _snack('Saved to Photos.');
    } on GalException catch (e) {
      _snack(e.type.message);
    } catch (e) {
      _snack('Could not save video: $e');
    }
  }

  Future<void> _share(BuildContext buttonContext) async {
    final box = buttonContext.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(widget.args.path, mimeType: 'video/mp4')],
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(widget.args.title, overflow: TextOverflow.ellipsis),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.tonalIcon(
              onPressed: () {
                if (_ready) _player.pause();
                context.go('/');
              },
              icon: const Icon(Icons.home_outlined, size: 20),
              label: const Text('Home'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: _error != null
                    ? Text(_error!)
                    : !_ready
                    ? const CircularProgressIndicator()
                    : GestureDetector(
                        onTap: () => setState(() {
                          _player.value.isPlaying ? _player.pause() : _player.play();
                        }),
                        child: AspectRatio(
                          aspectRatio: _player.value.aspectRatio,
                          child: VideoPlayer(_player),
                        ),
                      ),
              ),
            ),
            if (_ready) VideoProgressIndicator(_player, allowScrubbing: true),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: FilledButton.icon(
                onPressed: () {
                  _player.pause();
                  showPublishSheet(
                    context,
                    path: widget.args.path,
                    title: widget.args.title,
                    transcript: widget.args.transcript,
                    coverPath: widget.args.coverPath,
                    coverAtMs: widget.args.coverAtMs,
                    projectId: widget.args.projectId,
                  );
                },
                icon: const Icon(Icons.rocket_launch_outlined),
                label: const Text('Publish to your accounts'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _saved ? null : _save,
                      icon: Icon(_saved ? Icons.check : Icons.download),
                      label: Text(_saved ? 'Saved' : Platform.isMacOS ? 'Save video' : 'Save to Photos'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Builder(
                      builder: (buttonContext) => FilledButton.icon(
                        onPressed: () => _share(buttonContext),
                        icon: const Icon(Icons.ios_share),
                        label: const Text('Share'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
