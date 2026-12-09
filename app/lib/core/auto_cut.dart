import 'dart:math' as math;

import 'models/overlays.dart';
import 'models/take_edit.dart';

/// What AutoCut takes out.
class AutoCutOptions {
  const AutoCutOptions({
    this.maxPause = 0.6,
    this.fillers = true,
    this.repeats = true,
    this.padBefore = 0.12,
    this.padAfter = 0.18,
  });

  /// Silences longer than this (seconds) are cut down to the padding around the words.
  final double maxPause;

  /// Take out "um", "uh" and similar.
  final bool fillers;

  /// Take out a word said again straight away ("the the"), keeping the last one.
  final bool repeats;

  /// Room kept before and after the words, so cuts don't clip them.
  final double padBefore;
  final double padAfter;

  AutoCutOptions copyWith({double? maxPause, bool? fillers, bool? repeats}) => AutoCutOptions(
    maxPause: maxPause ?? this.maxPause,
    fillers: fillers ?? this.fillers,
    repeats: repeats ?? this.repeats,
    padBefore: padBefore,
    padAfter: padAfter,
  );
}

/// What AutoCut would do: the new clips and how much shorter the video gets.
class AutoCutResult {
  const AutoCutResult({
    required this.clips,
    required this.cuts,
    required this.fillers,
    required this.repeats,
    required this.secondsSaved,
  });

  final List<TakeClip> clips;

  /// How many stretches are taken out.
  final int cuts;

  /// How many filler words and repeated words are among them.
  final int fillers;
  final int repeats;
  final double secondsSaved;

  bool get changes => secondsSaved > 0.05;
}

/// A word said again within this many seconds counts as a restart.
const double kRepeatGap = 1.0;

/// Sounds that are only hesitation.
const kFillerWords = {'um', 'umm', 'uh', 'uhh', 'uhm', 'er', 'erm', 'ah', 'ahh', 'hmm', 'mm', 'mhm', 'eh'};

String _bare(String word) => word.toLowerCase().replaceAll(RegExp(r"[^\p{L}\p{N}']", unicode: true), '');

/// Cuts the pauses, filler words and repeated words out of the kept [current] clips, using
/// the words' times (take clock). Only ever removes: what you cut before stays cut. With no
/// words, nothing changes.
AutoCutResult autoCut(
  List<CaptionWord> words,
  List<TakeClip> current,
  double takeDuration, [
  AutoCutOptions options = const AutoCutOptions(),
]) {
  final kept = effectiveClips(current, takeDuration);
  final sorted = [...words.where((w) => _bare(w.text).isNotEmpty)]..sort((a, b) => a.start.compareTo(b.start));
  if (sorted.isEmpty) {
    return AutoCutResult(clips: kept, cuts: 0, fillers: 0, repeats: 0, secondsSaved: 0);
  }

  // Which words stay.
  var fillers = 0;
  var repeats = 0;
  final keep = <CaptionWord>[];
  for (var i = 0; i < sorted.length; i++) {
    final w = sorted[i];
    final bare = _bare(w.text);
    if (options.fillers && kFillerWords.contains(bare)) {
      fillers++;
      continue;
    }
    if (options.repeats && i + 1 < sorted.length) {
      final next = sorted[i + 1];
      if (_bare(next.text) == bare && next.start - w.end < kRepeatGap) {
        repeats++;
        continue;
      }
    }
    keep.add(w);
  }
  if (keep.isEmpty) {
    return AutoCutResult(clips: kept, cuts: 0, fillers: 0, repeats: 0, secondsSaved: 0);
  }

  // Speech with room around it, joined across short pauses. A dropped word's stretch is cut
  // only where it doesn't overlap a kept word's room.
  final speech = <(double, double)>[];
  for (final w in keep) {
    final s = math.max(0.0, w.start - options.padBefore);
    final e = math.min(takeDuration, w.end + options.padAfter);
    if (speech.isNotEmpty && s - speech.last.$2 <= options.maxPause) {
      speech[speech.length - 1] = (speech.last.$1, math.max(speech.last.$2, e));
    } else {
      speech.add((s, e));
    }
  }

  // Keep what's both in a current clip and in speech.
  final next = <TakeClip>[];
  for (final c in kept) {
    for (final (s, e) in speech) {
      final start = math.max(c.start, s);
      final end = math.min(c.end, e);
      if (end - start >= kMinClip) next.add(TakeClip(start, end));
    }
  }
  if (next.isEmpty) {
    return AutoCutResult(clips: kept, cuts: 0, fillers: 0, repeats: 0, secondsSaved: 0);
  }

  final saved = outputDuration(kept) - outputDuration(next);
  // A cut is each gap that opens inside or between the kept stretches.
  var cuts = 0;
  for (final c in kept) {
    final inside = next.where((n) => n.start >= c.start - 1e-9 && n.end <= c.end + 1e-9).toList();
    if (inside.isEmpty) {
      cuts++;
      continue;
    }
    if (inside.first.start - c.start > 0.05) cuts++;
    if (c.end - inside.last.end > 0.05) cuts++;
    cuts += inside.length - 1;
  }
  return AutoCutResult(clips: next, cuts: cuts, fillers: fillers, repeats: repeats, secondsSaved: math.max(0, saved));
}
