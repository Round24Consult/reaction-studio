import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/highlights.dart';
import 'package:reaction_studio/core/models/overlays.dart';
import 'package:reaction_studio/core/models/take_edit.dart';

void main() {
  test('laughing wins over everything else', () {
    final picks = findHighlights(
      takeDuration: 60,
      length: 10,
      moments: const [Moment(40, 43, 'laughter', 0.9)],
      words: [for (var t = 0.0; t < 60; t += 0.5) CaptionWord('word', t, t + 0.4)],
    );
    expect(picks.first.start <= 40 && picks.first.end >= 43, isTrue, reason: '${picks.first.start}-${picks.first.end}');
    expect(picks.first.reason, contains('laughing'));
    expect(picks.first.duration, closeTo(10, 1));
  });

  test('a loud stretch is picked when nothing else stands out', () {
    final loudness = [for (var i = 0; i < 120; i++) (i >= 80 && i < 100) ? 0.5 : 0.05]; // 20-25 s loud
    final picks = findHighlights(takeDuration: 30, length: 5, loudness: loudness);
    expect(picks.first.start, closeTo(20, 0.6));
    expect(picks.first.reason, contains('loud'));
  });

  test('picks do not overlap and start and end on words', () {
    final words = [for (var t = 0.0; t < 30; t += 1.0) CaptionWord('w', t + 0.3, t + 0.8)];
    final picks = findHighlights(takeDuration: 30, length: 6, words: words, count: 3);
    expect(picks, hasLength(3));
    for (var i = 0; i < picks.length; i++) {
      for (var j = i + 1; j < picks.length; j++) {
        expect(picks[i].end <= picks[j].start || picks[j].end <= picks[i].start, isTrue);
      }
    }
    for (final p in picks) {
      final startsOnWord = words.any((w) => (p.start - (w.start - 0.1)).abs() < 1e-9) || p.start == 0;
      expect(startsOnWord, isTrue, reason: 'start ${p.start}');
    }
  });

  test('a take shorter than the length is one clip of the whole take', () {
    final picks = findHighlights(takeDuration: 4, length: 15);
    expect(picks.single.start, 0);
    expect(picks.single.end, 4);
  });

  test('the clip keeps out what was already cut', () {
    const h = Highlight(start: 10, end: 20, score: 1, reason: '');
    expect(clipsFor(h, const [TakeClip(0, 12), TakeClip(15, 30)], 30), const [TakeClip(10, 12), TakeClip(15, 20)]);
    expect(clipsFor(h, const [], 30), const [TakeClip(10, 20)]);
  });
}
