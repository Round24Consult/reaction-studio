import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/auto_cut.dart';
import 'package:reaction_studio/core/models/overlays.dart';
import 'package:reaction_studio/core/models/take_edit.dart';

const noPad = AutoCutOptions(padBefore: 0, padAfter: 0);

void main() {
  test('long pauses between words are cut, short ones kept', () {
    const words = [
      CaptionWord('So', 1.0, 1.3),
      CaptionWord('this', 1.5, 1.8), // 0.2 s pause: kept
      CaptionWord('is', 3.0, 3.2), // 1.2 s pause: cut
      CaptionWord('it.', 3.3, 3.6),
    ];
    final r = autoCut(words, const [], 10, noPad);
    expect(r.clips, const [TakeClip(1.0, 1.8), TakeClip(3.0, 3.6)]);
    expect(r.secondsSaved, closeTo(10 - 1.4, 1e-9));
    // Before the first word, between the two groups, and after the last.
    expect(r.cuts, 3);
  });

  test('padding keeps a little room around the words', () {
    final r = autoCut(const [CaptionWord('Hi', 2, 2.5)], const [], 10);
    expect(r.clips.single.start, closeTo(2 - 0.12, 1e-9));
    expect(r.clips.single.end, closeTo(2.5 + 0.18, 1e-9));
  });

  test('filler words are taken out', () {
    const words = [
      CaptionWord('I', 0.0, 0.3),
      CaptionWord('um,', 0.9, 1.6),
      CaptionWord('think', 2.2, 2.6),
    ];
    final r = autoCut(words, const [], 3, noPad.copyWith(maxPause: 0.5));
    expect(r.clips, const [TakeClip(0.0, 0.3), TakeClip(2.2, 2.6)]);
    expect(r.fillers, 1);
    // Kept when you say so.
    final kept = autoCut(words, const [], 3, noPad.copyWith(maxPause: 0.7, fillers: false));
    expect(kept.clips, const [TakeClip(0.0, 2.6)]);
  });

  test('a word said again straight away keeps only the last one', () {
    const words = [
      CaptionWord('the', 0.0, 0.25),
      CaptionWord('the', 1.0, 1.25),
      CaptionWord('best', 1.3, 1.6),
    ];
    final r = autoCut(words, const [], 2, noPad.copyWith(maxPause: 0.5));
    expect(r.clips, const [TakeClip(1.0, 1.6)]);
    expect(r.repeats, 1);
  });

  test('what you cut before stays cut', () {
    const words = [CaptionWord('one', 1, 1.5), CaptionWord('two', 5, 5.5)];
    // 4–6 s was already deleted.
    final r = autoCut(words, const [TakeClip(0, 4), TakeClip(6, 10)], 10, noPad);
    expect(r.clips, const [TakeClip(1, 1.5)]);
  });

  test('no words: nothing changes', () {
    final r = autoCut(const [], const [TakeClip(0, 4)], 10);
    expect(r.clips, const [TakeClip(0, 4)]);
    expect(r.changes, isFalse);
  });

  test('only filler: nothing changes rather than cutting everything', () {
    final r = autoCut(const [CaptionWord('um', 1, 2)], const [], 5);
    expect(r.clips, const [TakeClip(0, 5)]);
    expect(r.changes, isFalse);
  });

  test('pieces too short to keep are dropped', () {
    final r = autoCut(const [CaptionWord('a', 1, 1.05), CaptionWord('word', 3, 3.5)], const [], 5, noPad);
    expect(r.clips, const [TakeClip(3, 3.5)]);
  });
}
