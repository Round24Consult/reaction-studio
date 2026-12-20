import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/effects.dart';
import 'package:reaction_studio/core/models/overlays.dart';
import 'package:reaction_studio/core/models/take_edit.dart';

import 'models_test.dart' show sampleProject;

void main() {
  const flash = EffectItem(id: 'e1', kind: EffectKind.zoomPunch, start: 5, end: 5.6, intensity: 0.9);
  const cover = CoverSettings(time: 5, title: 'WAIT FOR IT', boxed: true, color: 0xFFD60A, cy: 0.3);

  test('effects, the cut transition, the cover and the new adjustments round-trip through JSON', () {
    const adjust = Adjust(vibrance: 0.3, shadows: 0.4, highlights: 0.2, sharpen: 0.25, smooth: 0.6);
    final edit = const TakeEdit(
      effects: [flash],
      transition: CutTransition.fadeBlack,
      transitionDuration: 0.5,
      cameraAdjust: adjust,
    ).withCover(cover);
    final back = TakeEdit.fromJson(edit.toJson());
    expect(back, edit);
    expect(back.cover, cover);
    expect(back.cameraAdjust, adjust);
    expect(back.withCover(null).cover, isNull);
    // Older projects still read.
    final old = TakeEdit.fromJson(const {});
    expect(old.effects, isEmpty);
    expect((old.transition, old.cover), (CutTransition.none, null));
    expect(Adjust.fromJson(const {'brightness': 0.1, 'contrast': 1, 'saturation': 1, 'warmth': 0}).smooth, 0);
  });

  test('a preset changes the colour look but keeps the light and retouch', () {
    const mine = Adjust(brightness: 0.2, shadows: 0.5, smooth: 0.4);
    final mono = mine.withLook(Adjust.presets['Mono']!);
    expect(mono.saturation, 0);
    expect((mono.shadows, mono.smooth), (0.5, 0.4));
    expect(mono.look, Adjust.presets['Mono']);
  });

  test('the export request carries effects, the transition and the new adjustments', () {
    final base = sampleProject();
    final project = base.copyWith(
      edit: const TakeEdit(
        effects: [flash],
        transition: CutTransition.glitch,
        transitionDuration: 0.2,
        cameraAdjust: Adjust(smooth: 0.7, shadows: 0.3),
      ),
    );
    final req = buildExportRequest(
      project: project,
      aspect: project.aspect,
      spec: project.layoutFor(project.aspect),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
    );
    final e = req.effects!.single;
    expect((e.kind, e.start, e.end, e.intensity), (EffectKindSpec.zoomPunch, 5.0, 5.6, 0.9));
    expect(req.transition, TransitionKindSpec.glitch);
    expect(req.transitionDuration, 0.2);
    expect((req.cameraAdjust!.smooth, req.cameraAdjust!.shadows), (0.7, 0.3));
    expect(req.sourceAdjust, isNull);
  });

  test('the cover request puts the title on the cover frame, on the finished video clock', () {
    final base = sampleProject();
    final project = base.copyWith(edit: const TakeEdit(clips: [TakeClip(0, 2), TakeClip(4, 12)]).withCover(cover));
    final (req, at) = buildCoverRequest(
      project: project,
      aspect: project.aspect,
      spec: project.layoutFor(project.aspect),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
    );
    // 5 s of the take is 3 s of the finished video (2–4 s was cut).
    expect(at, 3);
    final title = req.overlays!.singleWhere((o) => o.id == 'cover-title');
    expect((title.text, title.textStyle, title.color, title.cy), ('WAIT FOR IT', OverlayTextStyle.box, 0xFFD60A, 0.3));
    expect(title.start < 5 && title.end > 5, isTrue);
    // No title: nothing extra drawn.
    final plain = project.copyWith(edit: project.edit.withCover(cover.copyWith(title: '')));
    final (req2, _) = buildCoverRequest(
      project: plain,
      aspect: plain.aspect,
      spec: plain.layoutFor(plain.aspect),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
    );
    expect(req2.overlays, isEmpty);
  });

  test('a photo is isolated from video edits and never changes the movie request', () {
    final old = CoverSettings.fromJson({'time': 5});
    expect(old, const CoverSettings(time: 5));
    final photo = cover.copyWith(photoFile: 'p/photo.jpg', previewFile: 'p/cover.jpg', fill: false, size: 0.12);
    expect(CoverSettings.fromJson(photo.toJson()), photo);
    expect(photo.copyWith(useVideo: true).photoFile, isNull);
    final project = sampleProject().copyWith(
      edit: const TakeEdit(effects: [flash], transition: CutTransition.zoom, cameraCutout: true).withCover(photo),
    );
    final (req, _) = buildCoverRequest(
      project: project,
      aspect: project.aspect,
      spec: project.layoutFor(project.aspect),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      resolve: (file) => '/root/$file',
    );
    expect(req.sourcePath, '/root/p/photo.jpg');
    expect(req.sourceIsImage, isTrue);
    expect(req.panes.single.content, PaneContent.source);
    expect(req.panes.single.fill, isFalse);
    expect(req.effects, isEmpty);
    expect(req.cameraCutout, isFalse);
    expect(req.transition, TransitionKindSpec.none);
    expect(req.overlays!.single.size, 0.12);
    final movie = buildExportRequest(
      project: project,
      aspect: project.aspect,
      spec: project.layoutFor(project.aspect),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/out.mp4',
    );
    expect(movie.sourcePath, '/s.mp4');
    expect(movie.effects, hasLength(1));
    expect(movie.overlays, isEmpty);
  });

  test('cover title stays visible when trimming removes the selected moment', () {
    final p = sampleProject().copyWith(edit: const TakeEdit(clips: [TakeClip(0, 2), TakeClip(9, 12)]).withCover(cover));
    final (req, at) = buildCoverRequest(
      project: p,
      aspect: p.aspect,
      spec: p.layoutFor(p.aspect),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
    );
    expect(at, 2);
    final title = req.overlays!.single;
    expect(title.start < 9 && title.end > 9, isTrue);
  });
}
