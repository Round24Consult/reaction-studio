import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:reaction_composer/reaction_composer.dart';

import 'status_card.dart';

const kLyricMaxLength = 12000;

/// A single layout for rehearsal and the silent movie used as the source.
class LyricRoll {
  LyricRoll(this.spec, Size card) : size = Size((card.width / 3).round() * 2.0, (card.height / 3).round() * 2.0) {
    final font = size.shortestSide * spec.lyricSize;
    _text = TextPainter(
      text: TextSpan(text: spec.text, style: statusTextStyle(spec, font).copyWith(height: 1.52)),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    )..layout(minWidth: size.width * .9, maxWidth: size.width * .9);
    final lines = _text.computeLineMetrics();
    lineCount = lines.length;
    final first = lines.first.height / 2;
    final last = _text.height - lines.last.height / 2;
    // A single line still moves through the reading area.
    travel = math.max(size.height * .34, last - first);
    _top = (size.height + travel - first - last) / 2;
  }

  final StatusSpec spec;
  final Size size;
  late final TextPainter _text;
  late final double _top, travel;
  late final int lineCount;
  int get suggestedSeconds => (lineCount * 2.5).round().clamp(5, 600);
  int get seconds => spec.scrollSeconds ?? suggestedSeconds;
  int get tileCount => 1 + (travel / size.height).ceil();
  double offset(double elapsed) {
    final hold = math.min(0.7, seconds * .12);
    return travel * ((elapsed - hold) / (seconds - 2 * hold)).clamp(0.0, 1.0);
  }

  void paintText(Canvas canvas, double y) {
    canvas.drawRect(Offset.zero & size, Paint()..color = spec.background);
    _text.paint(canvas, Offset(size.width * .05, _top - y));
  }

  void paintGuide(Canvas canvas) {
    final rect = Offset.zero & size;
    // Fade away from the reading line, keeping the background continuous.
    final bg = spec.background;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            for (final a in [0.95, 0.5, 0.0, 0.0, 0.5, 0.95]) bg.withValues(alpha: a),
          ],
          stops: const [0, .22, .43, .57, .78, 1],
        ).createShader(rect),
    );
    final y = size.height / 2;
    final w = size.width * .023;
    final marker = Paint()..color = const Color(0xE6FFFFFF);
    canvas.drawPath(
      Path()
        ..moveTo(w * .65, y - w * .55)
        ..lineTo(w * 1.45, y)
        ..lineTo(w * .65, y + w * .55)
        ..close(),
      marker,
    );
  }

  Future<void> _image(String path, void Function(Canvas) paint) async {
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder, Offset.zero & size));
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(size.width.toInt(), size.height.toInt());
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        if (bytes == null) throw StateError('Could not draw the lyrics.');
        await File(path).writeAsBytes(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  Future<void> write(ReactionComposer composer, Directory temp, String output) async {
    final tiles = <String>[];
    for (var i = 0; i < tileCount; i++) {
      final path = '${temp.path}/tile-$i.png';
      await _image(path, (canvas) => paintText(canvas, i * size.height));
      tiles.add(path);
    }
    final guide = '${temp.path}/guide.png';
    await _image(guide, paintGuide);
    await composer.scrollText(tiles, guide, output, 0, travel, seconds.toDouble());
  }

  void dispose() => _text.dispose();
}
