import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/features/common/fit_fill_view.dart';
import 'package:reaction_studio/features/studio/zoom_recorder.dart';

void main() {
  group('zoom over a take', () {
    const zoomed = ZoomValue(scale: 2, cx: 0.3, cy: 0.5);
    const closer = ZoomValue(scale: 3, cx: 0.7, cy: 0.4);

    test('untouched: the whole picture', () {
      expect(TakeZoomRecorder().track().isEmpty, isTrue);
    });

    test('set before recording: the whole take', () {
      final r = TakeZoomRecorder()..setStart(zoomed);
      r.begin(zoomed);
      final track = r.track();
      expect(track.keys, const [ZoomKey(0, zoomed)]);
      expect(track.valueAt(30), zoomed);
    });

    test('changed while recording: a move at that moment, eased by the export', () {
      final r = TakeZoomRecorder()..begin(ZoomValue.none);
      r.move(ZoomValue.none, zoomed, from: 2, now: 3);
      r.move(zoomed, closer, from: 5, now: 5.05); // a quick flick still takes a quarter second
      final track = r.track();
      expect([for (final k in track.keys) k.t], [0, 2, 3, 5, 5.25]);
      expect(track.valueAt(1), ZoomValue.none);
      expect(track.valueAt(2.5).scale, closeTo(1.5, 1e-9));
      expect(track.valueAt(4), zoomed);
      expect(track.valueAt(9), closer);
    });

    test('a move replaces a stretched one it starts inside, and times move with the take file', () {
      final r = TakeZoomRecorder()..begin(ZoomValue.none);
      r.move(ZoomValue.none, zoomed, from: 4, now: 4.05); // stretched to end at 4.25
      r.move(zoomed, closer, from: 4.1, now: 5.5);
      final keys = r.track(shift: 0.2, fileSec: 5.6).keys;
      expect(
        [for (final k in keys) k.t],
        [0, closeTo(4.2, 1e-9), closeTo(4.3, 1e-9), 5.6],
        reason: 'shifted, and held inside the file',
      );
      expect(keys[2].value, zoomed);
      expect(keys.last.value, closer);
    });

    test('a pinch that began before the take counts from its start', () {
      final r = TakeZoomRecorder()..begin(ZoomValue.none);
      r.move(ZoomValue.none, zoomed, now: 1);
      expect([for (final k in r.track().keys) k.t], [0, 0, 1]);
    });
  });

  group('the picture in the recording screen', () {
    Future<Rect> placed(WidgetTester tester, {required bool fill, ZoomValue zoom = ZoomValue.none}) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 360,
              height: 640,
              child: FitFillView(
                contentSize: const Size(1600, 900),
                fill: fill,
                zoom: zoom,
                builder: (_) => const ColoredBox(key: Key('picture'), color: Colors.red),
              ),
            ),
          ),
        ),
      );
      final window = tester.getRect(find.byType(FitFillView));
      return tester.getRect(find.byKey(const Key('picture')).last).shift(-window.topLeft);
    }

    testWidgets('fitted, then zoomed into its bands', (tester) async {
      final fitted = await placed(tester, fill: false);
      expect(fitted.width, closeTo(360, 0.01));
      expect(fitted.height, closeTo(202.5, 0.01));
      expect(fitted.center.dy, closeTo(320, 0.01));
      expect(find.byType(ImageFiltered), findsOneWidget, reason: 'a blurred copy behind the bands');

      final zoomed = await placed(tester, fill: false, zoom: const ZoomValue(scale: 2, cx: 0.25));
      expect(zoomed.height, closeTo(405, 0.01), reason: 'twice as tall, into the bands');
      expect(zoomed.left, closeTo(0, 0.01), reason: 'its left half across the window');

      await placed(tester, fill: false, zoom: const ZoomValue(scale: 4, cx: 0.25));
      expect(find.byType(ImageFiltered), findsNothing, reason: 'covered: no blurred copy needed');
    });

    testWidgets('filled, then moved along its cropped side', (tester) async {
      final filled = await placed(tester, fill: true);
      expect(filled.height, closeTo(640, 0.01));
      expect(filled.center.dx, closeTo(180, 0.01));
      final moved = await placed(tester, fill: true, zoom: const ZoomValue(cx: 0));
      expect(moved.left, closeTo(0, 0.01), reason: 'slid to its left edge, no gap');
    });
  });
}
