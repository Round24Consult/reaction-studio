import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/layout_math.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/status_card.dart';
import 'package:reaction_studio/core/lyric_roll.dart';
import 'package:reaction_studio/features/studio/status_composer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The text's laid-out height at [fontSize] when wrapped for a card of [box].
double textHeight(StatusSpec spec, double fontSize, Size box) {
  final painter = TextPainter(
    text: TextSpan(text: spec.text, style: statusTextStyle(spec, fontSize)),
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: box.width * kStatusTextWidth);
  final height = painter.height;
  painter.dispose();
  return height;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the card size', () {
    test('fills the video window of the starting layout', () {
      expect(statusCardSize(AspectPreset.portrait916), const Size(1350, 1080));
      expect(statusCardSize(AspectPreset.landscape169), const Size(1920, 1080));
    });

    test('has a 1080 px short side and the source window shape for every output', () {
      for (final aspect in AspectPreset.values) {
        final size = statusCardSize(aspect);
        expect(size.shortestSide, 1080, reason: aspect.name);
        final source = computePanes(
          LayoutSpec.defaultFor(aspect),
          canvasAspect: aspect.ratio,
          sourceAspect: 4 / 5,
        ).firstWhere((p) => p.kind == PaneKind.source);
        if (!source.isBubble) {
          expect(size.aspectRatio, closeTo(source.rect.w * aspect.ratio / source.rect.h, 0.01), reason: aspect.name);
        }
      }
    });
  });

  group('the font size', () {
    const box = Size(1350, 1080);

    test('is capped for a short text', () {
      expect(statusFontSize(const StatusSpec(text: 'Hi'), box), closeTo(1080 * kStatusMaxFont, 1e-9));
    });

    test('shrinks as the text grows, and the text still fits', () {
      var previous = double.infinity;
      for (final words in [5, 30, 120]) {
        final spec = StatusSpec(text: List.filled(words, 'reaction').join(' '));
        final size = statusFontSize(spec, box);
        expect(size, lessThanOrEqualTo(previous));
        expect(textHeight(spec, size, box), lessThanOrEqualTo(box.height * kStatusTextHeight + 0.5));
        previous = size;
      }
      expect(previous, lessThan(1080 * kStatusMaxFont));
    });

    test('a status at the length limit fits', () {
      final spec = StatusSpec(text: 'a' * kStatusMaxLength);
      final size = statusFontSize(spec, box);
      expect(size, greaterThan(1080 * kStatusMinFont));
      expect(textHeight(spec, size, box), lessThanOrEqualTo(box.height * kStatusTextHeight + 0.5));
    });

    test('scales with the card, so the screen and the picture break lines alike', () {
      final spec = StatusSpec(text: List.filled(40, 'status').join(' '));
      final small = statusFontSize(spec, box / 4);
      final large = statusFontSize(spec, box);
      expect(large / small, closeTo(4, 0.1));
    });
  });

  group('the spec', () {
    test('title is the first line, shortened, or a stand-in when empty', () {
      expect(const StatusSpec(text: '  Hello there \nsecond line').title, 'Hello there');
      expect(const StatusSpec(text: '   ').title, 'Text status');
      final long = StatusSpec(text: 'x' * 60).title;
      expect(long.length, 40);
      expect(long.endsWith('…'), isTrue);
    });

    test('Aa and the palette step through the fonts and colours and wrap around', () {
      var spec = const StatusSpec();
      for (var i = 0; i < kStatusFonts.length; i++) {
        spec = spec.nextFont();
      }
      expect(spec.font, 0);
      spec = spec.nextColor().nextColor();
      expect(spec.background, kStatusColors[2]);
    });
  });

  test('the card is drawn at its size, in its colour, with white text', () async {
    const spec = StatusSpec(text: 'What do you think?', color: 2);
    const size = Size(270, 216);
    final png = await renderStatusCard(spec, size);
    final codec = await ui.instantiateImageCodec(png);
    final image = (await codec.getNextFrame()).image;
    expect(image.width, 270);
    expect(image.height, 216);
    final rgba = (await image.toByteData())!.buffer.asUint8List();
    final colour = kStatusColors[2];
    expect(rgba.sublist(0, 3), [(colour.r * 255).round(), (colour.g * 255).round(), (colour.b * 255).round()]);
    var white = 0;
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i] > 245 && rgba[i + 1] > 245 && rgba[i + 2] > 245) white++;
    }
    expect(white, greaterThan(100));
    image.dispose();
    codec.dispose();
  });

  testWidgets('lyrics advance upwards with a short hold at both ends', (tester) async {
    for (final aspect in AspectPreset.values) {
      for (final lines in [1, 6, 100]) {
        final roll = LyricRoll(
          StatusSpec(text: List.filled(lines, 'Whistle').join('\n'), scrollSeconds: 30),
          statusCardSize(aspect),
        );
        expect(roll.lineCount, lines);
        expect(roll.travel, greaterThan(0));
        expect(roll.offset(.3), 0);
        expect(roll.offset(15), closeTo(roll.travel / 2, .001));
        expect(roll.offset(29.9), roll.travel);
        expect(roll.tileCount * roll.size.height, greaterThanOrEqualTo(roll.travel + roll.size.height));
        roll.dispose();
      }
    }
  });

  group('the composer', () {
    late List<(StatusSpec, Size)> saved;
    late SharedPreferences prefs;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      saved = [];
    });

    SourceItem item(StatusSpec spec) => SourceItem(
      id: 'status-1',
      title: spec.title,
      file: 'sources/status-1.jpg',
      duration: 0,
      width: 1350,
      height: 1080,
      fps: 0,
      origin: 'text',
      createdAt: DateTime(2026, 12, 13),
      kind: 'image',
    );

    Future<List<SourceItem?>> open(WidgetTester tester) async {
      final results = <SourceItem?>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            prefsProvider.overrideWithValue(prefs),
            statusSaverProvider.overrideWithValue((spec, size) async {
              saved.add((spec, size));
              return item(spec);
            }),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => results.add(
                  await Navigator.of(context)
                      .push<SourceItem>(MaterialPageRoute(builder: (_) => const StatusComposerScreen())),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return results;
    }

    Color background(WidgetTester tester) => tester.widget<Scaffold>(find.byType(Scaffold).last).backgroundColor!;

    testWidgets('shows send only once there is text', (tester) async {
      await open(tester);
      expect(find.text(kStatusHint), findsOneWidget);
      expect(find.byKey(const Key('status-send')), findsNothing);
      await tester.enterText(find.byKey(const Key('status-text')), '   ');
      await tester.pump();
      expect(find.byKey(const Key('status-send')), findsNothing);
      await tester.enterText(find.byKey(const Key('status-text')), 'Rate this');
      await tester.pump();
      expect(find.byKey(const Key('status-send')), findsOneWidget);
    });

    testWidgets('Aa and the palette change the font and colour', (tester) async {
      await open(tester);
      expect(background(tester), kStatusColors[0]);
      await tester.tap(find.byKey(const Key('status-colour')));
      await tester.pump();
      expect(background(tester), kStatusColors[1]);
      await tester.tap(find.byKey(const Key('status-font')));
      await tester.pump();
      final field = tester.widget<TextField>(find.byKey(const Key('status-text')));
      expect(field.style!.fontFamily, kStatusFonts[1].family);
    });

    testWidgets('send makes the card for the default output shape and returns the item', (tester) async {
      final results = await open(tester);
      await tester.enterText(find.byKey(const Key('status-text')), '  Which is better?  ');
      await tester.tap(find.byKey(const Key('status-font')));
      await tester.tap(find.byKey(const Key('status-colour')));
      await tester.tap(find.byKey(const Key('status-colour')));
      // The send button grows in.
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('status-send')));
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      final (spec, size) = saved.single;
      expect(spec.text, 'Which is better?');
      expect(spec.font, 1);
      expect(spec.color, 2);
      expect(size, const Size(1350, 1080));
      expect(results.single?.id, 'status-1');
      expect(find.byType(StatusComposerScreen), findsNothing);
    });

    testWidgets('scroll mode accepts long text, rehearses and saves exact timing', (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await open(tester);
      await tester.tap(find.byKey(const Key('status-lyrics')));
      await tester.pumpAndSettle();
      final text = List.filled(60, 'An original phrase').join('\n');
      await tester.enterText(find.byKey(const Key('status-text')), text);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('status-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('lyrics-preview')), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Pause preview'));
      await tester.pump();
      await tester.tap(find.byTooltip('Pause preview'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('15s'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15s'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('One second faster'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('lyrics-create')));
      await tester.pumpAndSettle();
      expect(saved.single.$1.text, text);
      expect(saved.single.$1.scrollSeconds, 14);
      expect(find.byType(StatusComposerScreen), findsNothing);
    });

    testWidgets('close returns nothing', (tester) async {
      final results = await open(tester);
      await tester.tap(find.byKey(const Key('status-close')));
      await tester.pumpAndSettle();
      expect(results, [null]);
      expect(saved, isEmpty);
    });
  });
}
