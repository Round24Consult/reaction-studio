import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/core/timeline.dart';

TimelineEvent play(double t, double pos) => TimelineEvent(t, TimelineEventType.play, pos);
TimelineEvent pause(double t, double pos) => TimelineEvent(t, TimelineEventType.pause, pos);
TimelineEvent seek(double t, double pos) => TimelineEvent(t, TimelineEventType.seek, pos);

void main() {
  group('buildSegments', () {
    test('straight playback is one play segment after a tiny lead-in freeze', () {
      final segs = buildSegments([play(0.05, 0)], cameraDuration: 10, sourceDuration: 60);
      expect(segs, [
        const Segment(0, 0.05, 0, freeze: true),
        const Segment(0.05, 10, 0, freeze: false),
      ]);
    });

    test('tap-to-pause freezes the frame while the camera keeps going', () {
      final segs = buildSegments(
        [play(0, 0), pause(4, 4), play(7, 4)],
        cameraDuration: 12,
        sourceDuration: 60,
      );
      expect(segs, [
        const Segment(0, 4, 0, freeze: false),
        const Segment(4, 7, 4, freeze: true),
        const Segment(7, 12, 4, freeze: false),
      ]);
    });

    test('seek while playing jumps the source position', () {
      final segs = buildSegments(
        [play(0, 0), seek(3, 30)],
        cameraDuration: 6,
        sourceDuration: 60,
      );
      expect(segs, [
        const Segment(0, 3, 0, freeze: false),
        const Segment(3, 6, 30, freeze: false),
      ]);
    });

    test('seek while paused moves the frozen frame', () {
      final segs = buildSegments(
        [play(0, 0), pause(2, 2), seek(3, 10), play(5, 10)],
        cameraDuration: 8,
        sourceDuration: 60,
      );
      expect(segs, [
        const Segment(0, 2, 0, freeze: false),
        const Segment(2, 3, 2, freeze: true),
        const Segment(3, 5, 10, freeze: true),
        const Segment(5, 8, 10, freeze: false),
      ]);
    });

    test('play past the end of the source holds the last frame', () {
      final segs = buildSegments([play(0, 0)], cameraDuration: 10, sourceDuration: 6);
      expect(segs, [
        const Segment(0, 6, 0, freeze: false),
        const Segment(6, 10, 6, freeze: true),
      ]);
    });

    test('pause-all (zero-length pause) leaves no gap or extra segment', () {
      final segs = buildSegments(
        [play(0, 0), pause(5, 5), play(5, 5)],
        cameraDuration: 9,
        sourceDuration: 60,
      );
      expect(segs.where((s) => s.freeze), isEmpty);
      expect(segs.first.camStart, 0);
      expect(segs.last.camEnd, 9);
      for (var i = 1; i < segs.length; i++) {
        expect(segs[i].camStart, closeTo(segs[i - 1].camEnd, 1e-9));
      }
    });

    test('positive offset plays the source later', () {
      final segs = buildSegments([play(0, 0)], cameraDuration: 5, sourceDuration: 60, offset: 0.5);
      expect(segs, [
        const Segment(0, 0.5, 0, freeze: true),
        const Segment(0.5, 5, 0, freeze: false),
      ]);
    });

    test('negative offset clamps at zero', () {
      final segs = buildSegments([play(0.2, 3)], cameraDuration: 5, sourceDuration: 60, offset: -1);
      expect(segs, [const Segment(0, 5, 3, freeze: false)]);
    });

    test('no events shows the first frame for the whole take', () {
      expect(
        buildSegments(const [], cameraDuration: 4, sourceDuration: 10),
        [const Segment(0, 4, 0, freeze: true)],
      );
    });

    test('segments always cover the full camera duration without overlap', () {
      final segs = buildSegments(
        [play(0.3, 0), pause(1.1, 0.8), seek(1.5, 20), play(2, 20), pause(9.9, 27.9)],
        cameraDuration: 11,
        sourceDuration: 25,
      );
      expect(segs.first.camStart, 0);
      expect(segs.last.camEnd, 11);
      for (var i = 1; i < segs.length; i++) {
        expect(segs[i].camStart, closeTo(segs[i - 1].camEnd, 1e-9));
      }
      for (final s in segs) {
        expect(s.sourceStart, lessThanOrEqualTo(25));
        if (!s.freeze) expect(s.sourceStart + s.duration, lessThanOrEqualTo(25 + 1e-9));
      }
    });
  });

  group('calibrate', () {
    test('shifts events by file length minus stopwatch length', () {
      final out = calibrate([play(0.1, 0), pause(3, 2.9)], stopwatchSec: 10, fileSec: 10.25);
      expect(out[0].t, closeTo(0.35, 1e-9));
      expect(out[1].t, closeTo(3.25, 1e-9));
    });

    test('limits the shift to one second', () {
      final out = calibrate([play(0, 0)], stopwatchSec: 10, fileSec: 14);
      expect(out.single.t, 1.0);
    });

    test('ignores missing durations', () {
      final events = [play(0.2, 0)];
      expect(calibrate(events, stopwatchSec: 0, fileSec: 5), events);
    });
  });

  group('sourceStateAt', () {
    final segs = buildSegments([play(0, 0), pause(4, 4), play(7, 4)], cameraDuration: 12, sourceDuration: 60);

    test('inside play', () {
      final s = sourceStateAt(segs, 2.5);
      expect(s.playing, isTrue);
      expect(s.position, closeTo(2.5, 1e-9));
    });

    test('inside freeze', () {
      final s = sourceStateAt(segs, 5);
      expect(s.playing, isFalse);
      expect(s.position, 4);
    });

    test('after resume', () {
      final s = sourceStateAt(segs, 9);
      expect(s.playing, isTrue);
      expect(s.position, closeTo(6, 1e-9));
    });

    test('past the end', () {
      final s = sourceStateAt(segs, 20);
      expect(s.playing, isFalse);
      expect(s.position, closeTo(9, 1e-9));
    });
  });

  group('screen recordings', () {
    test('the opening play moves to where the screen file starts', () {
      expect(alignToScreenStart([play(0, 0), pause(5, 4.96)], 0.04), [play(0.04, 0), pause(5, 4.96)]);
    });

    test('an offset never moves the play past the next event', () {
      expect(alignToScreenStart([play(0, 0), pause(0.02, 0)], 0.3), [play(0.02, 0), pause(0.02, 0)]);
    });

    test('other takes are left alone', () {
      final events = [play(0.1, 0), pause(2, 1.9)];
      expect(alignToScreenStart(events, 0.05), events);
      expect(alignToScreenStart([play(0, 0)], 0), [play(0, 0)]);
      expect(alignToScreenStart(const [], 0.2), isEmpty);
    });

    test('pause all skips the screen time that passed while the camera was paused', () {
      // Camera paused at 5 s (screen at 5 s); the screen ran 3 s more before resuming.
      final events = alignToScreenStart([play(0, 0), pause(5, 5), play(5, 8)], 0.05);
      final segs = buildSegments(events, cameraDuration: 9, sourceDuration: 12.05);
      expect(segs, [
        const Segment(0, 0.05, 0, freeze: true),
        const Segment(0.05, 5, 0, freeze: false),
        const Segment(5, 9, 8, freeze: false),
      ]);
    });
  });
}
