import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/social/queue_catalog.dart';

/// Reads the reviewed bytes once per cover, even when the MP4 stays the same.
class QueueCover extends StatefulWidget {
  const QueueCover({
    super.key,
    required this.video,
    this.videoPath,
    this.frame,
    this.expandable = true,
  });

  final ReadyVideo video;
  final String? videoPath;
  final WidgetBuilder? frame;
  final bool expandable;

  @override
  State<QueueCover> createState() => _QueueCoverState();
}

class _QueueCoverState extends State<QueueCover> {
  late Future<Uint8List?> _bytes = _load();

  Future<Uint8List?> _load() =>
      widget.video.readCover(videoPath: widget.videoPath);

  @override
  void didUpdateWidget(QueueCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video.coverSha256 != widget.video.coverSha256 ||
        oldWidget.video.path != widget.video.path ||
        oldWidget.videoPath != widget.videoPath) {
      _bytes = _load();
    }
  }

  Widget _fallback() =>
      widget.frame?.call(context) ??
      const Tooltip(
        message: 'Cover unavailable',
        child: Icon(Icons.broken_image_outlined),
      );

  @override
  Widget build(BuildContext context) {
    if (widget.video.coverPath == null) return _fallback();
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox.shrink();
        }
        final bytes = snapshot.data;
        if (bytes == null) return _fallback();
        final image = Image.memory(
          bytes,
          cacheHeight: 256,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => _fallback(),
        );
        if (!widget.expandable) return image;
        return Tooltip(
          message: 'View cover',
          child: InkWell(
            onTap: () => showDialog<void>(
              context: context,
              builder: (context) => Dialog(
                clipBehavior: Clip.antiAlias,
                child: AspectRatio(
                  aspectRatio: 9 / 16,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.memory(bytes, fit: BoxFit.contain),
                      Positioned(
                        right: 6,
                        top: 6,
                        child: IconButton.filledTonal(
                          tooltip: 'Close cover',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: image,
            ),
          ),
        );
      },
    );
  }
}
