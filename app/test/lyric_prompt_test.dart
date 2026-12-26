import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/status_card.dart';
import 'package:reaction_studio/features/studio/lyric_prompt.dart';

void main() {
  testWidgets('positions the cue near the lens without trimming the sides or stretching the video', (tester) async {
    const video = ColoredBox(color: Color(0xFFFFFFFF));
    await tester.pumpWidget(
      const Center(
        child: SizedBox(
          width: 300,
          height: 96,
          child: LyricPrompt(video: video, videoSize: Size(900, 720)),
        ),
      ),
    );
    final prompt = tester.getRect(find.byType(LyricPrompt));
    final frame = tester.getRect(find.byWidget(video));
    expect(prompt.size, const Size(300, 96));
    expect(frame.center.dx, prompt.center.dx);
    expect(frame.center.dy, closeTo(prompt.top + prompt.height * .3, .001));
    expect(frame.size, const Size(300, 240));
  });

  testWidgets('removes every lyric background and keeps white and fading text', (tester) async {
    const samples = [...kStatusColors, Color(0xFFFFFFFF), Color(0xFFCCCCCC)];
    final size = Size(samples.length.toDouble(), 1);
    await tester.pumpWidget(
      Center(
        child: RepaintBoundary(
          key: const Key('prompt'),
          child: SizedBox.fromSize(
            size: size,
            child: LyricPrompt(
              videoSize: size,
              video: Row(
                textDirection: TextDirection.ltr,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final color in samples) Expanded(child: ColoredBox(color: color))],
              ),
            ),
          ),
        ),
      ),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('prompt')));
    final bytes = await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        return (await image.toByteData())!.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    });
    // One RGBA pixel per swatch.
    for (var i = 0; i < kStatusColors.length; i++) {
      expect(bytes![4 * i + 3], 0, reason: 'Background ${samples[i]}');
    }
    final white = 4 * kStatusColors.length;
    expect(bytes!.sublist(white, white + 4), [255, 255, 255, 255]);
    expect(bytes.last, inExclusiveRange(0, 255));
  });
}
