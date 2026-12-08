import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/overlays.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/take_edit.dart';

import 'models_test.dart' show sampleProject;

List<CaptionWord> sentence(String text, {double start = 0, double step = 0.4}) {
  final words = text.split(' ');
  return [
    for (var i = 0; i < words.length; i++) CaptionWord(words[i], start + i * step, start + i * step + step * 0.8),
  ];
}

void main() {
  group('captions', () {
    test('words group into short lines, breaking after a sentence and at pauses', () {
      final words = [
        ...sentence('Hello everyone.'),
        ...sentence('Today we are reacting to a brand new video', start: 1),
        ...sentence('wow', start: 6),
      ];
      final cues = buildCues(words);
      expect(cues.map((c) => c.text), [
        'Hello everyone.',
        'Today we are reacting to',
        'a brand new video',
        'wow',
      ]);
      expect(cues.first.words.length, 2);
      for (var i = 0; i + 1 < cues.length; i++) {
        expect(cues[i].end, lessThanOrEqualTo(cues[i + 1].start), reason: 'never two at once');
      }
      expect(cues.last.end - cues.last.start, greaterThanOrEqualTo(0.7), reason: 'shows long enough to read');
    });

    test('long words still break lines by length', () {
      final cues = buildCues(sentence('extraordinarily unbelievable circumstances surrounding everything'));
      expect(cues.every((c) => c.text.length <= 40), isTrue);
      expect(cues.length, greaterThan(1));
    });

    test('editing a caption keeps it but drops the per-word timing', () {
      final cue = buildCues(sentence('one two')).single;
      expect(cue.withText('one two'), same(cue));
      final edited = cue.withText('one, two!');
      expect(edited.text, 'one, two!');
      expect(edited.words, isEmpty);
      expect((edited.start, edited.end), (cue.start, cue.end));
    });

    test('talking stretches merge across short pauses', () {
      final words = [
        const CaptionWord('a', 0, 0.3),
        const CaptionWord('b', 0.5, 0.9),
        const CaptionWord('c', 3, 3.4),
      ];
      expect(speechIntervals(words), [(0.0, 0.9), (3.0, 3.4)]);
    });
  });

  group('overlays', () {
    test('overlapping overlays spread over rows', () {
      const items = [
        OverlayItem(id: 'a', type: OverlayType.text, start: 0, end: 4),
        OverlayItem(id: 'b', type: OverlayType.text, start: 1, end: 2),
        OverlayItem(id: 'c', type: OverlayType.image, start: 2.5, end: 3),
        OverlayItem(id: 'd', type: OverlayType.video, start: 4, end: 6),
      ];
      expect(overlayRows(items), [0, 1, 1, 0]);
    });

    test('moving and scaling keeps an overlay on the frame and in size limits', () {
      const text = OverlayItem(id: 't', type: OverlayType.text, start: 0, end: 1, cx: 0.9, size: 0.1);
      final moved = text.moved(dx: 0.5, dy: -2, scale: 10);
      expect((moved.cx, moved.cy), (1.0, 0.0));
      expect(moved.size, OverlayItem.maxTextSize);
      const picture = OverlayItem(id: 'p', type: OverlayType.image, start: 0, end: 1, size: 0.5);
      expect(picture.moved(scale: 0.001).size, OverlayItem.minSize);
      expect(picture.visibleAt(0.5), isTrue);
      expect(picture.visibleAt(1), isFalse);
    });
  });

  test('the whole edit round-trips through JSON', () {
    final words = sentence('hello there friends');
    final edit = TakeEdit(
      overlays: const [
        OverlayItem(id: 't', type: OverlayType.text, start: 1, end: 3, text: 'Hi', textLook: TextLook.box, color: 0xFF3B30),
        OverlayItem(id: 'v', type: OverlayType.video, start: 2, end: 5, file: 'projects/p1/overlays/v.mov', mediaAspect: 0.5625),
      ],
      captions: Captions(words: words, cues: buildCues(words), look: CaptionLook.classic, duck: true, duckLevel: 0.2),
      sourceAdjust: Adjust.presets['Vivid']!,
      cameraAdjust: const Adjust(warmth: 0.4),
      cameraCutout: true,
    );
    expect(TakeEdit.fromJson(edit.toJson()), edit);
    expect(edit.overlay('v')!.mediaAspect, 0.5625);
    expect(edit.withOverlay(edit.overlay('t')!.copyWith(text: 'Yo')).overlay('t')!.text, 'Yo');
  });

  test('the export request carries overlays, captions, colour, cut-out and ducking', () {
    final words = sentence('one two three', start: 2);
    final project = sampleProject().copyWith(
      edit: TakeEdit(
        overlays: const [
          OverlayItem(id: 't', type: OverlayType.text, start: 1, end: 3, text: 'Hi', textLook: TextLook.outline),
          OverlayItem(id: 'p', type: OverlayType.image, start: 0, end: 12, file: 'projects/p1/overlays/p.png'),
        ],
        captions: Captions(words: words, cues: buildCues(words), duck: true, duckLevel: 0.25),
        cameraAdjust: Adjust.presets['Mono']!,
        cameraCutout: true,
      ),
    );
    ExportRequest request({bool show = true}) => buildExportRequest(
      project: show ? project : project.copyWith(edit: project.edit.copyWith(captions: project.edit.captions.copyWith(show: false))),
      aspect: AspectPreset.portrait916,
      spec: project.layoutFor(AspectPreset.portrait916),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
      resolve: (rel) => '/docs/$rel',
    );
    final req = request();
    expect(req.overlays!.map((o) => o.kind), [OverlayKind.text, OverlayKind.image]);
    expect(req.overlays![0].path, '', reason: 'text has no file');
    expect(req.overlays![1].path, '/docs/projects/p1/overlays/p.png');
    expect(req.overlays![0].textStyle, OverlayTextStyle.outline);
    expect(req.captions!.cues.single.text, 'one two three');
    expect(req.captions!.cues.single.words.length, 3);
    expect(req.captions!.style, CaptionStyleKind.highlight);
    expect(req.sourceAdjust, isNull, reason: 'no change, nothing sent');
    expect(req.cameraAdjust!.saturation, 0);
    expect(req.cameraCutout, isTrue);
    expect(req.duck!.level, 0.25);
    expect(req.duck!.starts.single, 2);
    expect(req.duck!.ends.single, closeTo(2 + 0.8 + 0.32, 1e-9));
    expect(request(show: false).captions, isNull, reason: 'hidden captions are not drawn');
    expect(request(show: false).duck, isNotNull, reason: 'ducking works without showing captions');

    final plain = buildExportRequest(
      project: sampleProject(),
      aspect: AspectPreset.portrait916,
      spec: sampleProject().layoutFor(AspectPreset.portrait916),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
    );
    expect(plain.overlays, isEmpty);
    expect(plain.captions, isNull);
    expect(plain.duck, isNull);
    expect(plain.cameraCutout, isFalse);
  });

  test('projects saved before overlays and captions load unchanged', () {
    final json = sampleProject().toJson();
    final edit = (json['edit'] as Map<String, dynamic>)
      ..remove('overlays')
      ..remove('captions')
      ..remove('sourceAdjust')
      ..remove('cameraAdjust')
      ..remove('cameraCutout');
    json['edit'] = edit;
    final p = ReactionProject.fromJson(json);
    expect(p.edit, const TakeEdit());
  });
}
