import 'models/take_edit.dart';
import 'models/timeline_event.dart';

/// A stretch of the camera timeline (seconds). In a play segment the source runs from
/// [sourceStart]; in a freeze segment it holds the frame at [sourceStart] with no sound.
class Segment {
  const Segment(this.camStart, this.camEnd, this.sourceStart, {required this.freeze});

  final double camStart;
  final double camEnd;
  final double sourceStart;
  final bool freeze;

  double get duration => camEnd - camStart;

  @override
  bool operator ==(Object other) =>
      other is Segment &&
      (other.camStart - camStart).abs() < 1e-6 &&
      (other.camEnd - camEnd).abs() < 1e-6 &&
      (other.sourceStart - sourceStart).abs() < 1e-6 &&
      other.freeze == freeze;

  @override
  int get hashCode => Object.hash(camStart.toStringAsFixed(4), camEnd.toStringAsFixed(4), freeze);

  @override
  String toString() =>
      '${freeze ? 'Freeze' : 'Play'}(${camStart.toStringAsFixed(3)}-${camEnd.toStringAsFixed(3)} @ ${sourceStart.toStringAsFixed(3)})';
}

const double _minSegment = 0.001;

/// Shifts events from the stopwatch clock onto the camera file's clock.
///
/// The stopwatch starts when startVideoRecording returns and stops with
/// stopVideoRecording. Both clocks end together, so the file's extra length is how much
/// earlier it began: shift = fileDuration - stopwatchDuration, limited to +/-1 s.
List<TimelineEvent> calibrate(
  List<TimelineEvent> events, {
  required double stopwatchSec,
  required double fileSec,
}) {
  if (stopwatchSec <= 0 || fileSec <= 0) return List.of(events);
  final shift = (fileSec - stopwatchSec).clamp(-1.0, 1.0).toDouble();
  return [
    for (final e in events) TimelineEvent((e.t + shift).clamp(0.0, fileSec).toDouble(), e.type, e.sourcePos),
  ];
}

/// For a recorded screen: the file starts [startOffset] seconds into the take (at the first
/// keyframe after recording began), so its opening `play` moves there. Until then the source
/// holds its first frame.
List<TimelineEvent> alignToScreenStart(List<TimelineEvent> events, double startOffset) {
  if (events.isEmpty || startOffset <= 0) return List.of(events);
  final first = events.first;
  if (first.type != TimelineEventType.play || first.t > 1e-6) return List.of(events);
  final limit = events.length > 1 ? events[1].t : double.infinity;
  final t = startOffset < limit ? startOffset : limit;
  return [TimelineEvent(t, first.type, first.sourcePos), ...events.skip(1)];
}

/// Turns a take's events into segments covering 0..[cameraDuration].
///
/// [offset] moves the source later (positive) or earlier (negative) against the camera.
/// Before the first event the source shows its starting frame. Play that runs past the end
/// of the source turns into a freeze on the last frame.
List<Segment> buildSegments(
  List<TimelineEvent> events, {
  required double cameraDuration,
  required double sourceDuration,
  double offset = 0,
}) {
  if (cameraDuration <= 0) return const [];
  final sorted = [
    for (final e in events) TimelineEvent((e.t + offset).clamp(0.0, cameraDuration).toDouble(), e.type, e.sourcePos),
  ]..sort((a, b) => a.t.compareTo(b.t));

  final lastFrame = sourceDuration > 0 ? sourceDuration : double.infinity;
  final out = <Segment>[];

  void addRaw(double start, double end, double pos, bool freeze) {
    if (end - start < _minSegment) return;
    final clampedPos = pos.clamp(0.0, lastFrame).toDouble();
    if (!freeze) {
      final remaining = lastFrame - clampedPos;
      final length = end - start;
      if (remaining <= _minSegment) {
        addRaw(start, end, lastFrame, true);
        return;
      }
      if (length > remaining) {
        out.add(Segment(start, start + remaining, clampedPos, freeze: false));
        addRaw(start + remaining, end, lastFrame, true);
        return;
      }
    }
    final seg = Segment(start, end, clampedPos, freeze: freeze);
    if (out.isNotEmpty) {
      final prev = out.last;
      final contiguous = (prev.camEnd - start).abs() < 1e-9;
      if (contiguous && prev.freeze && freeze && (prev.sourceStart - clampedPos).abs() < 1e-6) {
        out[out.length - 1] = Segment(prev.camStart, end, prev.sourceStart, freeze: true);
        return;
      }
      if (contiguous &&
          !prev.freeze &&
          !freeze &&
          ((prev.sourceStart + prev.duration) - clampedPos).abs() < 1e-6) {
        out[out.length - 1] = Segment(prev.camStart, end, prev.sourceStart, freeze: false);
        return;
      }
    }
    out.add(seg);
  }

  var playing = false;
  var pos = sorted.isEmpty ? 0.0 : sorted.first.sourcePos;
  var lastT = 0.0;
  for (final e in sorted) {
    addRaw(lastT, e.t, pos, !playing);
    switch (e.type) {
      case TimelineEventType.play:
        playing = true;
        pos = e.sourcePos;
      case TimelineEventType.pause:
        playing = false;
        pos = e.sourcePos;
      case TimelineEventType.seek:
        pos = e.sourcePos;
    }
    lastT = e.t;
  }
  addRaw(lastT, cameraDuration, pos, !playing);
  return out;
}

/// A stretch of the finished video where the source plays or holds still (for drawing the
/// timeline). Output-clock seconds.
class OutputPiece {
  const OutputPiece(this.start, this.end, {required this.freeze});

  final double start;
  final double end;
  final bool freeze;
}

/// The source's play and freeze stretches on the output clock, after cuts.
List<OutputPiece> outputPieces(List<Segment> segments, List<TakeClip> clips) {
  final out = <OutputPiece>[];
  var at = 0.0;
  for (final c in clips) {
    for (final s in segments) {
      final start = s.camStart > c.start ? s.camStart : c.start;
      final end = s.camEnd < c.end ? s.camEnd : c.end;
      if (end - start > 1e-6) {
        out.add(OutputPiece(at + start - c.start, at + end - c.start, freeze: s.freeze));
      }
    }
    at += c.duration;
  }
  return out;
}
