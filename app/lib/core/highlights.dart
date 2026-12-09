import 'dart:math' as math;

import 'models/overlays.dart';
import 'models/take_edit.dart';

/// A stretch of the take where it heard laughing or excitement (take clock).
class Moment {
  const Moment(this.start, this.end, this.kind, this.confidence);

  final double start;
  final double end;

  /// "laughter" or "excitement".
  final String kind;
  final double confidence;
}

/// A suggested clip (take clock) and why it was picked.
class Highlight {
  const Highlight({required this.start, required this.end, required this.score, required this.reason});

  final double start;
  final double end;
  final double score;
  final String reason;

  double get duration => end - start;
}

/// The best stretches of about [length] seconds of the take: laughing and excitement count most,
/// then loud moments, then steady talking. Each starts at the start of a word and ends at the end
/// of one (when there are words), and they don't overlap. Best first.
List<Highlight> findHighlights({
  required double takeDuration,
  required double length,
  List<CaptionWord> words = const [],
  List<Moment> moments = const [],
  List<double> loudness = const [],
  double step = 0.25,
  int count = 3,
}) {
  if (takeDuration <= 0) return const [];
  final span = math.min(length, takeDuration);
  // A score for every quarter second.
  const res = 0.25;
  final n = math.max(1, (takeDuration / res).ceil());
  final laugh = List<double>.filled(n, 0);
  final excite = List<double>.filled(n, 0);
  final talk = List<double>.filled(n, 0);
  final loud = List<double>.filled(n, 0);
  int cell(double t) => (t / res).floor().clamp(0, n - 1);
  for (final m in moments) {
    for (var i = cell(m.start); i <= cell(math.max(m.start, m.end - 1e-6)); i++) {
      if (m.kind == 'laughter') {
        laugh[i] = math.max(laugh[i], m.confidence);
      } else {
        excite[i] = math.max(excite[i], m.confidence);
      }
    }
  }
  for (final w in words) {
    for (var i = cell(w.start); i <= cell(math.max(w.start, w.end - 1e-6)); i++) {
      talk[i] = 1;
    }
  }
  if (loudness.isNotEmpty) {
    // How far above the take's usual level each moment is.
    final sorted = [...loudness]..sort();
    final median = sorted[sorted.length ~/ 2];
    final spread = math.max(1e-4, sorted[(sorted.length * 0.9).floor().clamp(0, sorted.length - 1)] - median);
    for (var i = 0; i < n; i++) {
      final j = ((i * res) / step).floor().clamp(0, loudness.length - 1);
      loud[i] = ((loudness[j] - median) / spread).clamp(0.0, 2.0);
    }
  }
  final score = [for (var i = 0; i < n; i++) 3 * laugh[i] + 2 * excite[i] + loud[i] + 0.6 * talk[i]];
  // Running sums for quick window totals.
  final sums = List<double>.filled(n + 1, 0);
  for (var i = 0; i < n; i++) {
    sums[i + 1] = sums[i] + score[i];
  }
  final w = math.max(1, (span / res).round());

  // Snap a window to whole words: it starts at the word under (or just after) its start and ends
  // at the end of the word under (or just before) its end.
  final sortedWords = [...words]..sort((a, b) => a.start.compareTo(b.start));
  (double, double) snap(double s, double e) {
    if (sortedWords.isEmpty) return (s, e);
    var start = s;
    for (final word in sortedWords) {
      if (word.end > s) {
        if (word.start < e) start = word.start;
        break;
      }
    }
    var end = e;
    for (final word in sortedWords.reversed) {
      if (word.start < e) {
        if (word.end > start) end = word.end;
        break;
      }
    }
    return (math.max(0, start - 0.1), math.min(takeDuration, end + 0.15));
  }

  final picks = <Highlight>[];
  final taken = <(double, double)>[];
  final candidates = [for (var i = 0; i + w <= n; i++) i]
    ..sort((a, b) => (sums[b + w] - sums[b]).compareTo(sums[a + w] - sums[a]));
  for (final i in candidates) {
    if (picks.length >= count) break;
    final (s, e) = snap(i * res, math.min(takeDuration, (i + w) * res));
    if (taken.any((t) => s < t.$2 && e > t.$1)) continue;
    taken.add((s, e));
    double part(List<double> xs) => xs.sublist(i, i + w).fold(0.0, (a, b) => a + b);
    final reasons = [
      if (part(laugh) > 0.5) 'laughing',
      if (part(excite) > 0.5) 'cheers or gasps',
      if (part(loud) > w * 0.3) 'loud moments',
      if (part(talk) > w * 0.6) 'lots of talking',
    ];
    picks.add(
      Highlight(
        start: s,
        end: e,
        score: sums[i + w] - sums[i],
        reason: reasons.isEmpty ? 'a steady stretch' : reasons.join(', '),
      ),
    );
  }
  return picks;
}

/// The kept clips that make the video just [h] (take clock), within what's kept now.
List<TakeClip> clipsFor(Highlight h, List<TakeClip> current, double takeDuration) {
  final kept = effectiveClips(current, takeDuration);
  final out = <TakeClip>[];
  for (final c in kept) {
    final s = math.max(c.start, h.start);
    final e = math.min(c.end, h.end);
    if (e - s >= kMinClip) out.add(TakeClip(s, e));
  }
  return out.isEmpty ? [TakeClip(h.start, h.end)] : out;
}
