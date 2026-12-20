import 'dart:math' as math;

import 'models/audio_items.dart';
import 'models/overlays.dart';
import 'models/reaction_project.dart';
import 'models/take_edit.dart';
import 'timeline.dart';

// Editing when the video you react to plays, separately from your camera. The timing is a
// list of segments on the take clock (before the sync offset): play a stretch of the video at
// some speed, or hold one frame. Each edit keeps what comes after it consistent: pausing
// makes the rest play later instead of skipping it, skipping drops a part of the video, and a
// speed change carries on from where the faster or slower part ends.

/// Speeds offered for a stretch of the video.
const kVideoSpeeds = <double>[0.5, 0.75, 1, 1.5, 2, 3];

/// Shortest stretch an edit may leave, in seconds.
const double kMinVideoPiece = 0.1;

/// The video's timing before the sync offset: as edited, or as recorded. Holding the last
/// frame once the video runs out isn't part of it: that's worked out afresh each time (see
/// [normalizeTiming]), so an edit earlier on never turns it into a pause you didn't make.
List<Segment> baseTiming(ReactionProject p) =>
    p.edit.sourceTiming ??
    _withoutEndHolds(
      buildSegments(p.events, cameraDuration: p.cameraDuration, sourceDuration: p.sourceDuration),
      p.sourceDuration,
    );

/// Joins "play until the video ends, then hold its last frame" back into one play stretch.
List<Segment> _withoutEndHolds(List<Segment> segments, double sourceDuration) {
  final out = <Segment>[];
  for (final s in segments) {
    final prev = out.isEmpty ? null : out.last;
    if (prev != null &&
        s.freeze &&
        (s.sourceStart - sourceDuration).abs() < 1e-6 &&
        !prev.freeze &&
        (prev.sourceEnd - sourceDuration).abs() < 1e-3) {
      out[out.length - 1] = prev.copyWith(camEnd: s.camEnd);
    } else {
      out.add(s);
    }
  }
  return out;
}

/// What the video does over the whole take, with the sync offset applied. Empty for a photo.
List<Segment> sourceSegments(ReactionProject p) {
  if (p.standalone) return const [];
  if (p.sourceIsImage) return const [];
  final timing = p.edit.sourceTiming;
  if (timing == null) {
    return buildSegments(
      p.events,
      cameraDuration: p.cameraDuration,
      sourceDuration: p.sourceDuration,
      offset: p.syncOffset,
    );
  }
  return normalizeTiming(
    [for (final s in timing) s.copyWith(camStart: s.camStart + p.syncOffset, camEnd: s.camEnd + p.syncOffset)],
    takeDuration: p.cameraDuration,
    sourceDuration: p.sourceDuration,
  );
}

/// Makes [pieces] cover 0..[takeDuration] exactly: clipped to the take, gaps filled with the
/// frame shown before them and positions kept inside the video. With [holdAtEnd], play that
/// runs past the end of the video becomes a hold on its last frame (for showing and
/// exporting; saved timing leaves it out). Splits are kept.
List<Segment> normalizeTiming(
  List<Segment> pieces, {
  required double takeDuration,
  required double sourceDuration,
  bool holdAtEnd = true,
}) {
  final last = sourceDuration > 0 ? sourceDuration : double.infinity;
  final sorted = [...pieces]..sort((a, b) => a.camStart.compareTo(b.camStart));
  final out = <Segment>[];

  void add(Segment s) {
    if (s.duration < 0.001) return;
    final start = s.sourceStart.clamp(0.0, last).toDouble();
    if (holdAtEnd && !s.freeze && start + s.duration * s.speed > last + 1e-6) {
      // Plays until the video ends, then holds its last frame.
      final playFor = (last - start) / s.speed;
      if (playFor >= 0.001) out.add(s.copyWith(camEnd: s.camStart + playFor, sourceStart: start));
      out.add(Segment(s.camStart + math.max(0, playFor), s.camEnd, last, freeze: true));
      return;
    }
    out.add(s.copyWith(sourceStart: start));
  }

  var at = 0.0;
  var shown = sorted.isEmpty ? 0.0 : sorted.first.sourceStart;
  for (var s in sorted) {
    if (s.camEnd <= at + 1e-9) continue;
    if (s.camStart < at) {
      // Starts before where we are (clipped at 0 or overlapping): drop the part already covered.
      final cut = at - s.camStart;
      s = s.copyWith(camStart: at, sourceStart: s.freeze ? s.sourceStart : s.sourceStart + cut * s.speed);
    }
    if (s.camStart >= takeDuration) break;
    if (s.camStart > at + 1e-9) add(Segment(at, s.camStart, shown, freeze: true));
    if (s.camEnd > takeDuration) s = s.copyWith(camEnd: takeDuration);
    add(s);
    at = s.camEnd;
    shown = math.min(out.isEmpty ? s.sourceEnd : out.last.sourceEnd, last);
  }
  if (at < takeDuration - 1e-9) add(Segment(at, takeDuration, shown, freeze: true));
  return out;
}

/// Index of the segment at take time [t] (the last one past the end).
int pieceAt(List<Segment> pieces, double t) {
  for (var i = 0; i < pieces.length; i++) {
    if (t < pieces[i].camEnd) return i;
  }
  return pieces.length - 1;
}

/// Where the video is at take time [t].
double sourceAt(List<Segment> pieces, double t) {
  if (pieces.isEmpty) return 0;
  final s = pieces[pieceAt(pieces, t)];
  if (s.freeze) return s.sourceStart;
  return s.sourceStart + (t.clamp(s.camStart, s.camEnd) - s.camStart) * s.speed;
}

/// Adds [delta] to the video position of every segment from [from] on.
List<Segment> _ripple(List<Segment> pieces, int from, double delta) => [
  for (var j = 0; j < pieces.length; j++)
    j < from ? pieces[j] : pieces[j].copyWith(sourceStart: math.max(0, pieces[j].sourceStart + delta)),
];

/// Splits the segment at [t]; unchanged when either part would be too short.
List<Segment> splitTiming(List<Segment> pieces, double t) {
  if (pieces.isEmpty) return pieces;
  final i = pieceAt(pieces, t);
  final s = pieces[i];
  if (t - s.camStart < kMinVideoPiece || s.camEnd - t < kMinVideoPiece) return pieces;
  final second = s.copyWith(camStart: t, sourceStart: s.freeze ? s.sourceStart : sourceAt(pieces, t));
  return [...pieces.sublist(0, i), s.copyWith(camEnd: t), second, ...pieces.sublist(i + 1)];
}

/// Pauses segment [i] (holds its first frame) or plays it (from the frame it holds). What
/// comes after carries on from where the video got to, so nothing is skipped or repeated.
List<Segment> setPaused(List<Segment> pieces, int i, bool paused) {
  final s = pieces[i];
  if (s.freeze == paused) return pieces;
  final changed = [...pieces]..[i] = s.copyWith(freeze: paused, speed: paused ? 1 : s.speed);
  return _ripple(changed, i + 1, paused ? -s.duration * s.speed : s.duration);
}

/// Drops the part of the video segment [i] plays: from there on everything plays further on.
List<Segment> skipPiece(List<Segment> pieces, int i) {
  final s = pieces[i];
  if (s.freeze) return pieces;
  return _ripple(pieces, i, s.duration * s.speed);
}

/// Plays segment [i] at [speed]; what follows carries on from where it now ends.
List<Segment> setSpeed(List<Segment> pieces, int i, double speed) {
  final s = pieces[i];
  if (s.freeze || (s.speed - speed).abs() < 1e-9) return pieces;
  final changed = [...pieces]..[i] = s.copyWith(speed: speed);
  return _ripple(changed, i + 1, s.duration * (speed - s.speed));
}

/// Starts the video at [sourceTime] (skipping its beginning, or showing more of it).
List<Segment> startVideoAt(List<Segment> pieces, double sourceTime) {
  if (pieces.isEmpty) return pieces;
  final lowest = pieces.map((s) => s.sourceStart).reduce(math.min);
  final delta = math.max(sourceTime - pieces.first.sourceStart, -lowest);
  return _ripple(pieces, 0, delta);
}

/// Ends the video at take time [t]: from there it holds the frame shown at [t].
List<Segment> endVideoAt(List<Segment> pieces, double t) {
  if (pieces.isEmpty) return pieces;
  final frame = sourceAt(pieces, t);
  final split = splitTiming(pieces, t);
  final keep = [for (final s in split) if (s.camEnd <= t + 1e-9) s];
  if (keep.isEmpty) return [Segment(0, pieces.last.camEnd, frame, freeze: true)];
  return [...keep, Segment(keep.last.camEnd, pieces.last.camEnd, frame, freeze: true)];
}

/// Project an output range back to the kept portions of the take, skipping cuts.
List<TakeClip> keptRanges(List<TakeClip> clips, double start, double end) {
  final out = <TakeClip>[];
  var at = 0.0;
  for (final clip in clips) {
    final s = math.max(start, at);
    final e = math.min(end, at + clip.duration);
    if (e > s) out.add(TakeClip(clip.start + s - at, clip.start + e - at));
    at += clip.duration;
  }
  return out;
}

/// Speech times on the camera clock for automatic pauses and ducking.
/// A voice-over lives on the output clock, even after a cut.
List<(double, double)> commentaryIntervals(ReactionProject p) {
  final clips = effectiveClips(p.edit.clips, p.cameraDuration);
  final intervals = <(double, double)>[];
  if (p.micVolume > 0) {
    for (final (s, e) in speechIntervals(p.edit.captions.words)) {
      for (final c in clips) {
        final start = math.max(s, c.start);
        final end = math.min(e, c.end);
        if (end > start) intervals.add((start, end));
      }
    }
  }
  for (final a in p.edit.audio) {
    if (a.kind != AudioKind.voiceover || a.volume <= 0) continue;
    for (final piece in audioPieces(a, clips)) {
      for (final span in keptRanges(clips, piece.at, piece.end)) {
        intervals.add((span.start, span.end));
      }
    }
  }
  return intervals..sort((a, b) => a.$1.compareTo(b.$1));
}

/// Hold while speaking, carrying on from the same frame afterwards. Only
/// playing portions shift the rest of the source. Existing freezes stay put.
List<Segment> pauseForCommentary(List<Segment> base, List<(double, double)> speech, double offset) {
  final ranges = <(double, double)>[];
  for (final (s, e) in [...speech]..sort((a, b) => a.$1.compareTo(b.$1))) {
    if (e <= s) continue;
    if (ranges.isNotEmpty && s - offset <= ranges.last.$2) {
      ranges.last = (ranges.last.$1, math.max(ranges.last.$2, e - offset));
    } else {
      ranges.add((s - offset, e - offset));
    }
  }
  final out = <Segment>[];
  var delay = 0.0;
  var i = 0;
  for (final seg in base) {
    var at = seg.camStart;
    void add(double end, bool hold) {
      if (end <= at) return;
      final pos = seg.sourceStart + (seg.freeze ? 0 : (at - seg.camStart) * seg.speed) - delay;
      out.add(Segment(at, end, math.max(0, pos), freeze: hold || seg.freeze, speed: hold ? 1 : seg.speed));
      if (hold && !seg.freeze) delay += (end - at) * seg.speed;
      at = end;
    }

    while (i < ranges.length && ranges[i].$2 <= at) {
      i++;
    }
    for (var j = i; !seg.freeze && j < ranges.length && ranges[j].$1 < seg.camEnd; j++) {
      add(ranges[j].$1, false);
      add(math.min(ranges[j].$2, seg.camEnd), true);
    }
    add(seg.camEnd, false);
  }
  return out;
}

/// Jump back in the source at the playhead, keeping the camera running.
List<Segment> replaySource(List<Segment> base, double t, double seconds) {
  if (base.isEmpty || seconds <= 0 || t < 0 || t >= base.last.camEnd) {
    return base;
  }
  final split = splitTiming(base, t);
  final i = pieceAt(split, t);
  if ((split[i].camStart - t).abs() > 0.001 || split[i].freeze) return base;
  return _ripple(split, i, -math.min(seconds, split[i].sourceStart));
}
