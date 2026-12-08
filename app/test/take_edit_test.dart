import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/edit_history.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/timeline.dart';
import 'package:reaction_studio/features/editor/zoom_layer.dart';

import 'models_test.dart' show sampleProject;

void main() {
  group('clips', () {
    test('no clips keeps the whole take', () {
      expect(effectiveClips(const [], 12), const [TakeClip(0, 12)]);
    });

    test('clips are sorted, clamped to the take and never overlap', () {
      final clips = effectiveClips(const [TakeClip(8, 20), TakeClip(-1, 3), TakeClip(2, 5)], 12);
      expect(clips, const [TakeClip(0, 3), TakeClip(3, 5), TakeClip(8, 12)]);
    });

    test('output time maps to take time and back, skipping the cut', () {
      const clips = [TakeClip(0, 2), TakeClip(5, 9)];
      expect(outputDuration(clips), 6);
      expect(clipOutputStarts(clips), [0, 2]);
      expect(outputToTake(clips, 1), 1);
      expect(outputToTake(clips, 2.5), 5.5);
      expect(outputToTake(clips, 99), 9);
      expect(takeToOutput(clips, 6), 3);
      expect(takeToOutput(clips, 3), 2, reason: 'a cut moment lands where the next clip starts');
      expect(clipIndexAt(clips, 1.9), 0);
      expect(clipIndexAt(clips, 2.0), 1);
      expect(clipIndexAt(clips, 99), 1);
    });

    test('split cuts a clip in two, but not right at its ends', () {
      const clips = [TakeClip(0, 10)];
      expect(splitAt(clips, 4), const [TakeClip(0, 4), TakeClip(4, 10)]);
      expect(splitAt(clips, 0.1), clips);
      expect(splitAt(clips, 9.95), clips);
      expect(splitAt(clips, 12), clips);
    });

    test('delete keeps at least one clip', () {
      const clips = [TakeClip(0, 4), TakeClip(4, 10)];
      expect(removeClip(clips, 0), const [TakeClip(4, 10)]);
      expect(removeClip(const [TakeClip(4, 10)], 0), const [TakeClip(4, 10)]);
      expect(removeClip(clips, 5), clips);
    });

    test('trims stay between the neighbours and keep a minimum length', () {
      const clips = [TakeClip(0, 3), TakeClip(5, 8), TakeClip(9, 12)];
      expect(trimStart(clips, 1, 4)[1], const TakeClip(4, 8));
      expect(trimStart(clips, 1, 1)[1], const TakeClip(3, 8), reason: 'stops at the clip before');
      expect(trimStart(clips, 1, 7.99)[1], const TakeClip(8 - kMinClip, 8));
      expect(trimEnd(clips, 1, 8.5, 12)[1], const TakeClip(5, 8.5));
      expect(trimEnd(clips, 1, 11, 12)[1], const TakeClip(5, 9), reason: 'stops at the clip after');
      expect(trimEnd(clips, 2, 20, 12)[2], const TakeClip(9, 12), reason: 'stops at the end of the take');
      expect(trimStart(const [TakeClip(2, 2.1)], 0, 0)[0].start, 0, reason: 'short clips never throw');
    });

    test('output pieces follow play and freeze stretches across cuts', () {
      final segments = [
        const Segment(0, 4, 0, freeze: false),
        const Segment(4, 6, 4, freeze: true),
        const Segment(6, 10, 4, freeze: false),
      ];
      final pieces = outputPieces(segments, const [TakeClip(2, 5), TakeClip(8, 10)]);
      expect([for (final p in pieces) (p.start, p.end, p.freeze)], [
        (0.0, 2.0, false),
        (2.0, 3.0, true),
        (3.0, 5.0, false),
      ]);
    });
  });

  group('zoom', () {
    test('no keys is the whole picture; one key holds everywhere', () {
      expect(const ZoomTrack().valueAt(3), ZoomValue.none);
      const track = ZoomTrack([ZoomKey(2, ZoomValue(scale: 2, cx: 0.25, cy: 0.5))]);
      expect(track.valueAt(0), const ZoomValue(scale: 2, cx: 0.25, cy: 0.5));
      expect(track.valueAt(99).scale, 2);
    });

    test('between keys it eases in and out, and holds outside them', () {
      const track = ZoomTrack([
        ZoomKey(0, ZoomValue()),
        ZoomKey(4, ZoomValue(scale: 3, cx: 0.5, cy: 0.5)),
      ]);
      expect(track.valueAt(-1).scale, 1);
      expect(track.valueAt(2).scale, closeTo(2, 1e-9), reason: 'halfway is halfway');
      expect(track.valueAt(1).scale, lessThan(1.5), reason: 'eases in');
      expect(track.valueAt(5).scale, 3);
    });

    test('the magnified part stays inside the picture', () {
      final v = const ZoomValue(scale: 2, cx: 0.05, cy: 0.99).clamped();
      expect(v.cx, 0.25);
      expect(v.cy, 0.75);
      expect(const ZoomValue(scale: 9).clamped().scale, ZoomValue.maxScale);
      expect(const ZoomValue(scale: 0.3).clamped().scale, 1);
    });

    test('without animation an edit changes the whole video', () {
      final track = const ZoomTrack()
          .withValue(3, const ZoomValue(scale: 2))
          .withValue(8, const ZoomValue(scale: 3));
      expect(track.keys.length, 1);
      expect(track.valueAt(0).scale, 3);
    });

    test('with keyframes an edit changes or adds the key at the playhead', () {
      var track = const ZoomTrack().withKeyAt(0).withKeyAt(5);
      expect(track.animated, isTrue);
      track = track.withValue(5.02, const ZoomValue(scale: 2));
      expect(track.keys.length, 2, reason: 'within the same moment');
      expect(track.keys[1].value.scale, 2);
      track = track.withValue(2, const ZoomValue(scale: 1.5));
      expect([for (final k in track.keys) k.t], [0, 2, 5]);
      expect(track.withoutKeyAt(2.01).keys.length, 2);
      expect(track.withKeyAt(5).keys.length, 3, reason: 'no duplicate key');
    });

    test('a filled window shows less of the picture than a fitted one', () {
      expect(visibleFraction(scale: 2, pictureAspect: 16 / 9, windowAspect: 16 / 9, fill: true), (0.5, 0.5));
      final wide = visibleFraction(scale: 1, pictureAspect: 16 / 9, windowAspect: 9 / 8, fill: true);
      expect(wide.$1, closeTo((9 / 8) / (16 / 9), 1e-9));
      expect(wide.$2, 1);
      expect(visibleFraction(scale: 2, pictureAspect: 16 / 9, windowAspect: 9 / 8, fill: false), (0.5, 0.5));
    });
  });

  test('edits round-trip through JSON', () {
    const edit = TakeEdit(
      clips: [TakeClip(0, 2), TakeClip(5, 9)],
      sourceZoom: ZoomTrack([ZoomKey(1, ZoomValue(scale: 2, cx: 0.3, cy: 0.6))]),
      cameraZoom: ZoomTrack([ZoomKey(0, ZoomValue()), ZoomKey(3, ZoomValue(scale: 1.5))]),
      background: BackgroundStyle(kind: BackgroundKind.color, color: 0xFFFF9500),
    );
    expect(TakeEdit.fromJson(edit.toJson()), edit);
    expect(TakeEdit.fromJson(null), const TakeEdit());
    expect(edit.background.red, 1);
    expect(edit.background.green, closeTo(0x95 / 255, 1e-9));
    expect(edit.background.blue, 0);
  });

  test('undo and redo restore edits but never the list of exports', () {
    final history = UndoStack<EditSnapshot>();
    final start = sampleProject();
    history.record(EditSnapshot.of(start));
    final edited = start.copyWith(micVolume: 0.2, edit: const TakeEdit(clips: [TakeClip(0, 5)]));
    final exported = edited.copyWith(exports: const []);
    final back = history.undo(EditSnapshot.of(exported))!.applyTo(exported);
    expect(back.micVolume, start.micVolume);
    expect(back.edit, const TakeEdit());
    expect(back.exports, isEmpty, reason: 'exports made after the edit stay listed');
    expect(history.canUndo, isFalse);
    expect(history.canRedo, isTrue);
    final again = history.redo(EditSnapshot.of(back))!.applyTo(back);
    expect(again.micVolume, 0.2);
    history.record(EditSnapshot.of(again));
    expect(history.canRedo, isFalse, reason: 'a new change clears redo');
  });
}
