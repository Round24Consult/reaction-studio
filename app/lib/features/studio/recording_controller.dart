import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:screen_mirror/screen_mirror.dart';
import 'package:video_player/video_player.dart';

import '../../core/models/timeline_event.dart';

enum RecState { idle, countdown, recording, paused, saving }

class RecordingResult {
  const RecordingResult({
    required this.path,
    required this.stopwatchSec,
    required this.events,
    this.screen,
    this.screenError,
  });

  final String path;
  final double stopwatchSec;
  final List<TimelineEvent> events;

  /// The Mac screen recorded with the take (screen mode).
  final MirrorRecording? screen;

  /// Why the screen recording is missing, in screen mode.
  final String? screenError;
}

/// Runs a take: records the camera and logs what the source player does on the camera's
/// clock, so the export can rebuild the source timeline (including pauses) afterwards.
/// With a photo as the source there is no [player] and nothing to log. With a mirrored Mac
/// screen ([mirror]) the screen is recorded alongside the camera and pauses are logged on its
/// clock.
class RecordingController extends ChangeNotifier {
  RecordingController({required this.camera, required this.player, required this.composer, this.mirror}) {
    player?.addListener(_onPlayer);
  }

  CameraController camera;
  final VideoPlayerController? player;
  final ReactionComposer composer;
  final ScreenMirror? mirror;

  RecState _state = RecState.idle;
  RecState get state => _state;

  int _countdown = 0;
  int get countdown => _countdown;

  final Stopwatch _clock = Stopwatch();
  Duration get elapsed => _clock.elapsed;

  final List<TimelineEvent> _events = [];
  List<TimelineEvent> get events => List.unmodifiable(_events);

  Timer? _ticker;
  bool _resumeSourceAfterPause = false;
  bool _endLogged = false;
  bool _cancelRequested = false;
  bool _disposed = false;

  bool get isActive => _state == RecState.recording || _state == RecState.paused;

  double get _t => _clock.elapsedMicroseconds / 1e6;

  void _set(RecState s) {
    _state = s;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<double> _sourcePos() async {
    final mirror = this.mirror;
    if (mirror != null) return mirror.recordedSeconds();
    final player = this.player;
    if (player == null) return 0;
    final pos = await player.position ?? player.value.position;
    return pos.inMicroseconds / 1e6;
  }

  Future<void> _log(TimelineEventType type, [double? pos]) async {
    final t = _t; // the moment it happened, before any await
    final p = pos ?? await _sourcePos();
    _events.add(TimelineEvent(t, type, p));
  }

  void _onPlayer() {
    final player = this.player;
    if (player == null) return;
    final v = player.value;
    if (_state == RecState.recording && v.isCompleted && !_endLogged) {
      _endLogged = true;
      _events.add(TimelineEvent(_t, TimelineEventType.pause, v.duration.inMicroseconds / 1e6));
      _notify();
    }
  }

  /// Counts down, then records and starts the source. In screen mode the screen is written to
  /// [screenPath].
  Future<void> start({String? screenPath, int countdownSeconds = 3}) async {
    if (_state != RecState.idle) return;
    _cancelRequested = false;
    _countdown = countdownSeconds;
    _set(RecState.countdown);
    while (_countdown > 0) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (_cancelRequested || _disposed) {
        _countdown = 0;
        _set(RecState.idle);
        return;
      }
      _countdown--;
      _notify();
    }
    try {
      await composer.configureRecordingAudioSession();
    } catch (e) {
      debugPrint('audio session: $e');
    }
    final player = this.player;
    if (player != null) {
      final v = player.value;
      if (v.isCompleted || (v.duration > Duration.zero && v.position >= v.duration)) {
        await player.seekTo(Duration.zero);
      }
      if (player.value.isPlaying) await player.pause();
    }
    if (_cancelRequested || _disposed) {
      _set(RecState.idle);
      return;
    }
    try {
      await camera.startVideoRecording();
    } catch (e) {
      _set(RecState.idle);
      rethrow;
    }
    _events.clear();
    _endLogged = false;
    _clock
      ..reset()
      ..start();
    final mirror = this.mirror;
    if (mirror != null) {
      try {
        await mirror.startRecording(screenPath!);
      } catch (e) {
        _clock.stop();
        try {
          await camera.stopVideoRecording();
        } catch (_) {}
        _set(RecState.idle);
        rethrow;
      }
      // The file's real start (its first keyframe) is known at stop; see alignToScreenStart.
      _events.add(TimelineEvent(0, TimelineEventType.play, 0));
    }
    if (player != null) {
      await _log(TimelineEventType.play);
      await player.play();
    }
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) => _notify());
    _set(RecState.recording);
  }

  void cancelCountdown() => _cancelRequested = true;

  /// Tap on the video: pause or resume the source. While recording the camera keeps going.
  Future<void> toggleSource() async {
    final player = this.player;
    if (player == null) return;
    if (_state == RecState.recording) {
      if (player.value.isPlaying) {
        await player.pause();
        await _log(TimelineEventType.pause);
      } else {
        if (player.value.isCompleted) {
          await player.seekTo(Duration.zero);
          await _log(TimelineEventType.seek, 0);
        }
        _endLogged = false;
        await _log(TimelineEventType.play);
        await player.play();
      }
    } else if (_state == RecState.idle) {
      if (player.value.isPlaying) {
        await player.pause();
      } else {
        if (player.value.isCompleted) await player.seekTo(Duration.zero);
        await player.play();
      }
    }
    _notify();
  }

  Future<void> seekSource(Duration to) async {
    final player = this.player;
    if (player == null) return;
    await player.seekTo(to);
    if (isActive) {
      _endLogged = false;
      await _log(TimelineEventType.seek, to.inMicroseconds / 1e6);
    }
    _notify();
  }

  /// Pauses the camera and the source together.
  Future<void> pauseAll() async {
    if (_state != RecState.recording) return;
    await camera.pauseVideoRecording();
    _clock.stop();
    if (mirror != null) {
      // The screen file keeps going; resuming jumps to wherever it is then.
      await _log(TimelineEventType.pause);
      _set(RecState.paused);
      return;
    }
    _resumeSourceAfterPause = player?.value.isPlaying ?? false;
    if (_resumeSourceAfterPause) {
      await player!.pause();
      await _log(TimelineEventType.pause);
    }
    _set(RecState.paused);
  }

  Future<void> resumeAll() async {
    if (_state != RecState.paused) return;
    await camera.resumeVideoRecording();
    final mirror = this.mirror;
    if (mirror != null) {
      _events.add(TimelineEvent(_t, TimelineEventType.play, await mirror.recordedSeconds()));
      _clock.start();
      _set(RecState.recording);
      return;
    }
    if (_resumeSourceAfterPause) await _log(TimelineEventType.play);
    _clock.start();
    if (_resumeSourceAfterPause) await player?.play();
    _set(RecState.recording);
  }

  /// Stops recording and returns the camera file and the event log.
  Future<RecordingResult?> stop() async {
    if (!isActive) return null;
    _set(RecState.saving);
    final file = await camera.stopVideoRecording();
    _clock.stop();
    _ticker?.cancel();
    if (player?.value.isPlaying ?? false) await player!.pause();
    MirrorRecording? screen;
    String? screenError;
    final mirror = this.mirror;
    if (mirror != null) {
      try {
        screen = await mirror.stopRecording();
      } catch (e) {
        screenError = e is PlatformException ? (e.message ?? e.code) : e.toString();
      }
    }
    return RecordingResult(
      path: file.path,
      stopwatchSec: _t,
      events: List.of(_events),
      screen: screen,
      screenError: screenError,
    );
  }

  void reset() {
    _events.clear();
    _clock.reset();
    _set(RecState.idle);
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    player?.removeListener(_onPlayer);
    super.dispose();
  }
}
