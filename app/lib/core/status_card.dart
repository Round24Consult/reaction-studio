import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'layout_math.dart';
import 'models/export_preset.dart';
import 'models/layout_spec.dart';

/// A typed status to react to: white text on a solid colour, like a WhatsApp text status.
/// It becomes a picture in the library, shown where the video would be.

/// A font for the status text. [family] null is the system font.
class StatusFont {
  const StatusFont(this.label, this.family);

  final String label;
  final String? family;
}

/// iOS system fonts, so nothing is bundled. Aa steps through them.
const kStatusFonts = [
  StatusFont('Classic', null),
  StatusFont('Serif', 'Georgia'),
  StatusFont('Typewriter', 'Courier New'),
  StatusFont('Handwriting', 'Noteworthy'),
  StatusFont('Modern', 'Futura'),
];

/// Background colours; the palette button steps through them.
const kStatusColors = [
  Color(0xFF7ACBA5), // teal
  Color(0xFF1F7A5C), // dark green
  Color(0xFF2E6FD8), // blue
  Color(0xFF4A3FB5), // indigo
  Color(0xFF8E44AD), // purple
  Color(0xFFD9468C), // pink
  Color(0xFFD93B3B), // red
  Color(0xFFE8772E), // orange
  Color(0xFFC9A227), // amber
  Color(0xFF8B5A3C), // brown
  Color(0xFF4F6372), // slate
  Color(0xFF111111), // black
];

/// WhatsApp's limit for a text status.
const kStatusMaxLength = 700;

/// Shown while there is no text yet, and used to size it.
const kStatusHint = 'Type a status';

/// The text wraps within this share of the card's width and fits within this share of its height.
const double kStatusTextWidth = 0.88;
const double kStatusTextHeight = 0.88;

/// Font size limits, as shares of the card's shorter side.
const double kStatusMaxFont = 0.16;
const double kStatusMinFont = 0.02;

/// The pixel length of the card's shorter side.
const double kStatusCardShortSide = 1080;

class StatusSpec {
  const StatusSpec({this.text = '', this.font = 0, this.color = 0, this.scrollSeconds, this.lyricSize = .082});

  final String text;

  /// Null for a static status.
  final int? scrollSeconds;
  final double lyricSize;

  /// Index into [kStatusFonts].
  final int font;

  /// Index into [kStatusColors].
  final int color;

  StatusFont get statusFont => kStatusFonts[font % kStatusFonts.length];
  Color get background => kStatusColors[color % kStatusColors.length];

  /// The library title: the first line, shortened.
  String get title {
    final first = text.trim().split('\n').first.trim();
    if (first.isEmpty) return 'Text status';
    return first.length <= 40 ? first : '${first.substring(0, 39).trimRight()}…';
  }

  StatusSpec copyWith({String? text, int? font, int? color, int? scrollSeconds, double? lyricSize}) => StatusSpec(
    text: text ?? this.text,
    font: font ?? this.font,
    color: color ?? this.color,
    scrollSeconds: scrollSeconds ?? this.scrollSeconds,
    lyricSize: lyricSize ?? this.lyricSize,
  );

  StatusSpec nextFont() => copyWith(font: (font + 1) % kStatusFonts.length);
  StatusSpec nextColor() => copyWith(color: (color + 1) % kStatusColors.length);
}

/// The text style at [fontSize]; the composer and the card use the same one.
TextStyle statusTextStyle(StatusSpec spec, double fontSize) => TextStyle(
  color: const Color(0xFFFFFFFF),
  fontFamily: spec.statusFont.family,
  fontWeight: FontWeight.w700,
  fontSize: fontSize,
  height: 1.25,
);

TextPainter _painter(StatusSpec spec, double fontSize, double maxWidth) => TextPainter(
  text: TextSpan(text: spec.text.isEmpty ? kStatusHint : spec.text, style: statusTextStyle(spec, fontSize)),
  textAlign: TextAlign.center,
  textDirection: TextDirection.ltr,
)..layout(maxWidth: maxWidth);

/// The largest font size at which the text fits a card of size [box]. Proportional to the box,
/// so the composer on screen and the picture break lines in the same places.
double statusFontSize(StatusSpec spec, Size box) {
  final short = math.min(box.width, box.height);
  final maxWidth = box.width * kStatusTextWidth;
  final maxHeight = box.height * kStatusTextHeight;
  bool fits(double size) {
    final painter = _painter(spec, size, maxWidth);
    final ok = painter.height <= maxHeight;
    painter.dispose();
    return ok;
  }

  var lo = short * kStatusMinFont;
  var hi = short * kStatusMaxFont;
  if (fits(hi)) return hi;
  for (var i = 0; i < 14; i++) {
    final mid = (lo + hi) / 2;
    if (fits(mid)) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// The card's size in pixels: the shape of the video's window in the studio's starting layout
/// for [aspect], so the card fills it. Other layouts fit it over a blurred copy, which is the
/// same solid colour.
Size statusCardSize(AspectPreset aspect) {
  final canvas = aspect.ratio;
  var ratio = 4 / 5;
  for (final pane in computePanes(LayoutSpec.defaultFor(aspect), canvasAspect: canvas, sourceAspect: ratio)) {
    if (pane.kind == PaneKind.source && !pane.isBubble && pane.rect.h > 0) {
      ratio = pane.rect.w * canvas / pane.rect.h;
    }
  }
  return ratio >= 1
      ? Size((kStatusCardShortSide * ratio).roundToDouble(), kStatusCardShortSide)
      : Size(kStatusCardShortSide, (kStatusCardShortSide / ratio).roundToDouble());
}

/// Draws the card at [size] pixels and returns it as a PNG.
Future<Uint8List> renderStatusCard(StatusSpec spec, Size size) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, Offset.zero & size);
  canvas.drawRect(Offset.zero & size, Paint()..color = spec.background);
  if (spec.text.isNotEmpty) {
    final painter = _painter(spec, statusFontSize(spec, size), size.width * kStatusTextWidth);
    painter.paint(canvas, Offset((size.width - painter.width) / 2, (size.height - painter.height) / 2));
    painter.dispose();
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(size.width.round(), size.height.round());
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('Could not draw the status.');
    return data.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
