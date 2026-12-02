import 'dart:async';

import 'package:video_player/video_player.dart';

import '../../core/timeline.dart';

/// Keeps the source player where the export will put it, following the camera player.
class PreviewSync {
  PreviewSync({required this.camera, required this.source, required this._segments});

  final VideoPlayerController camera;
  final VideoPlayerController source;
  List<Segment> _segments;
  Timer? _timer;
  bool _busy = false;

  set segments(List<Segment> value) {
    _segments = value;
    _tick(force: true);
  }

  void start() {
    _timer ??= Timer.periodic(const Duration(milliseconds: 120), (_) => _tick());
    _tick(force: true);
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Call after seeking the camera so the source jumps at once.
  Future<void> resync() => _tick(force: true);

  Future<void> _tick({bool force = false}) async {
    if (_busy) return;
    _busy = true;
    try {
      final camPos = await camera.position ?? camera.value.position;
      final t = camPos.inMicroseconds / 1e6;
      final want = sourceStateAt(_segments, t);
      final shouldPlay = camera.value.isPlaying && want.playing;
      final srcPos = ((await source.position) ?? source.value.position).inMicroseconds / 1e6;
      final drift = (srcPos - want.position).abs();
      if (force || drift > (shouldPlay ? 0.3 : 0.05)) {
        await source.seekTo(Duration(microseconds: (want.position * 1e6).round()));
      }
      if (shouldPlay && !source.value.isPlaying) {
        await source.play();
      } else if (!shouldPlay && source.value.isPlaying) {
        await source.pause();
      }
    } finally {
      _busy = false;
    }
  }
}
