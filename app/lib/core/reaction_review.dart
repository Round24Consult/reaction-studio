import 'dart:io';
import 'dart:math' as math;

import 'package:reaction_composer/reaction_composer.dart';

import 'models/audio_items.dart';
import 'models/overlays.dart';
import 'models/reaction_project.dart';
import 'models/take_edit.dart';
import 'source_timing.dart';

/// All review times are on the finished video's clock, including after cuts.
typedef Span = ({double start, double end});

List<Span> _merge(Iterable<Span> input, double duration) {
  final sorted = input.toList()..sort((a, b) => a.start.compareTo(b.start));
  final result = <Span>[];
  for (final s in sorted) {
    final start = math.max(0.0, s.start);
    final end = math.min(s.end, duration);
    if (end <= start) continue;
    if (result.isNotEmpty && result.last.end + 0.001 >= start) {
      result.last = (start: result.last.start, end: math.max(result.last.end, end));
    } else {
      result.add((start: start, end: end));
    }
  }
  return result;
}

double secondsOf(List<Span> spans) => spans.fold(0.0, (sum, s) => sum + s.end - s.start);

List<Span> _uncovered(List<Span> plays, List<Span> speech) {
  final out = <Span>[];
  var i = 0;
  for (final play in plays) {
    var at = play.start;
    while (i < speech.length && speech[i].end <= at) {
      i++;
    }
    for (var j = i; j < speech.length && speech[j].start < play.end; j++) {
      if (speech[j].start > at) out.add((start: at, end: speech[j].start));
      at = math.max(at, speech[j].end);
    }
    if (at < play.end) out.add((start: at, end: play.end));
  }
  return out..sort((a, b) => (b.end - b.start).compareTo(a.end - a.start));
}

/// Peak of quarter-second RMS windows, after volume controls. This measures
/// signal, not whether the words are intelligible above the backing track.
double? peakDb(TakeAnalysisSpec? a) {
  if (a == null || a.loudness.isEmpty) return null;
  final peak = a.loudness.reduce(math.max);
  return peak < 0.00001 ? -100 : 20 * math.log(peak) / math.ln10;
}

class ReactionReview {
  ReactionReview(this.project, {this.voice, this.mix}) {
    final clips = effectiveClips(project.edit.clips, project.cameraDuration);
    duration = outputDuration(clips);
    playback = _merge([
      for (final s in sourceSegments(project))
        if (!s.freeze) (start: takeToOutput(clips, s.camStart), end: takeToOutput(clips, s.camEnd)),
    ], duration);
    final captions = project.edit.captions;
    // Do not transcribe the full mix. That would count the singer as the creator.
    final hasOver = project.edit.audio.any(
      (a) => a.kind == AudioKind.voiceover && a.volume > 0 && audioPieces(a, clips).isNotEmpty,
    );
    usesCaptions = captions.hasTranscript && project.micVolume > 0 && project.edit.voiceFile == null;
    speechKnown = voice != null && (voice!.classified == true || (usesCaptions && !hasOver) || voiceSilent);
    final track = project.edit.whistles;
    whistles = _merge([
      if (project.micVolume > 0 && track != null)
        for (final n in track.active) (start: takeToOutput(clips, n.start), end: takeToOutput(clips, n.end)),
      if (track == null && !voiceSilent && voice?.classified == true)
        for (final m in voice!.moments)
          if (m.kind == 'whistling') (start: m.start, end: m.end),
    ], duration);
    final spoken = _merge([
      if (!voiceSilent && usesCaptions)
        for (final (start, end) in speechIntervals(captions.words))
          (start: takeToOutput(clips, start), end: takeToOutput(clips, end)),
      if (!voiceSilent && (!usesCaptions || hasOver) && voice?.classified == true)
        for (final m in voice!.moments)
          if (m.kind == 'speech') (start: m.start, end: m.end),
    ], duration);
    speech = _uncovered(spoken, whistles)..sort((a, b) => a.start.compareTo(b.start));
    music = _merge([
      if (mix != null)
        for (final m in mix!.moments)
          if (m.kind == 'music' || m.kind == 'singing') (start: m.start, end: m.end),
    ], duration);
    gaps = speechKnown ? _uncovered(playback, _merge([...speech, ...whistles], duration)) : [];
    solo = project.sourceVolume == 0 || track?.backing == 0 ? whistles : _uncovered(whistles, playback);
  }
  final ReactionProject project;
  final TakeAnalysisSpec? voice;
  final TakeAnalysisSpec? mix;
  late final double duration;
  late final List<Span> playback, speech, gaps, music, whistles, solo;
  late final bool speechKnown, usesCaptions;
  bool get voiceSilent => (peakDb(voice) ?? 0) <= -80;
  double get longestPlay => playback.fold(0.0, (best, s) => math.max(best, s.end - s.start));

  /// Compare aligned RMS windows. A louder mix can also reflect other added sounds.
  double? get soloSuggestion {
    final mic = voice, full = mix;
    if (mic == null ||
        full == null ||
        mic.step <= 0 ||
        full.step != mic.step ||
        project.sourceVolume == 0 ||
        project.edit.whistles?.backing == 0 ||
        duration < 4) {
      return null;
    }
    double? best;
    var ratio = 1.5;
    final count = math.min(mic.loudness.length, full.loudness.length);
    for (final w in whistles) {
      for (var i = (w.start / mic.step).floor(); i < count && i * mic.step < w.end; i++) {
        final t = math.max(w.start, i * mic.step);
        if (mic.loudness[i] < 0.001 || !playback.any((s) => t >= s.start && t < s.end)) continue;
        final r = full.loudness[i] / mic.loudness[i];
        if (r > ratio) {
          ratio = r;
          best = math.min(w.start, duration - 4);
        }
      }
    }
    return best;
  }

  String get markerCsv {
    final rows = [
      for (final entry in {
        'speech': speech,
        'whistle': whistles,
        'music': music,
        'whistle_without_source': solo,
      }.entries)
        for (final s in entry.value) (s, entry.key),
    ]..sort((a, b) => a.$1.start.compareTo(b.$1.start));
    return [
      'start_seconds,end_seconds,label',
      for (final (s, kind) in rows) '${s.start.toStringAsFixed(3)},${s.end.toStringAsFixed(3)},$kind',
    ].join('\r\n');
  }

  List<(double, double)> get pauseRanges {
    final clips = effectiveClips(project.edit.clips, project.cameraDuration);
    return [
      for (final s in speech)
        for (final c in keptRanges(clips, s.start, s.end)) (c.start, c.end),
    ];
  }
}

/// Fresh requests prevent a solo or mute from leaking into preview/export.
/// Render all three versions through the export engine so cuts, fades, source
/// speed, mic cleanup and ducking agree sample-for-sample.
Future<ReactionReview> listenToEdit(
  ReactionProject project,
  ReactionComposer composer,
  ExportRequest Function(ReactionProject) build, {
  required bool Function() active,
}) async {
  final dir = await Directory.systemTemp.createTemp('reaction-review');
  try {
    final voice = project.copyWith(
      sourceVolume: 0,
      edit: project.edit.copyWith(audio: project.edit.audio.where((a) => a.kind == AudioKind.voiceover).toList()),
    );
    final voicePath = '${dir.path}/voice.m4a';
    final mixPath = '${dir.path}/mix.m4a';
    final sourcePath = '${dir.path}/source.m4a';
    void check() {
      if (!active()) throw StateError('Review closed');
    }

    check();
    await composer.renderAudio(build(voice), voicePath);
    check();
    final voices = await composer.inspectAudio(voicePath);
    check();
    final reference = !project.sourceIsImage && project.sourceVolume > 0;
    if (reference) {
      final source = build(project)
        ..micVolume = 0
        ..audioClips = [];
      await composer.renderAudio(source, sourcePath);
      check();
    }
    await composer.renderAudio(build(project), mixPath);
    check();
    final mix = await composer.inspectAudio(mixPath, referencePath: reference ? sourcePath : null);
    return ReactionReview(project, voice: voices, mix: mix);
  } finally {
    await dir.delete(recursive: true).catchError((_) => dir);
  }
}
