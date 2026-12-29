import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/core/services/library_store.dart';
import 'package:reaction_studio/core/services/media_import.dart';

ReactionProject sampleProject() => ReactionProject(
  id: 'p1',
  createdAt: DateTime.utc(2026, 12, 2, 10),
  sourceId: 's1',
  sourceFile: 'sources/s1.mp4',
  sourceTitle: 'Clip',
  sourceDuration: 30,
  sourceWidth: 1920,
  sourceHeight: 1080,
  sourceFps: 59.94,
  cameraFile: 'projects/p1/camera.mov',
  cameraDuration: 12,
  events: const [
    TimelineEvent(0, TimelineEventType.play, 0),
    TimelineEvent(4, TimelineEventType.pause, 4),
    TimelineEvent(6, TimelineEventType.play, 4),
  ],
  aspect: AspectPreset.portrait916,
  layouts: {
    AspectPreset.portrait916: const LayoutSpec(type: LayoutType.splitVertical, splitRatio: 0.4),
    AspectPreset.landscape169: LayoutSpec.defaultFor(AspectPreset.landscape169),
  },
  sourceVolume: 0.7,
  micVolume: 0.9,
  syncOffset: 0.1,
  exports: [
    ExportRecord(file: 'projects/p1/exports/a.mp4', aspect: AspectPreset.portrait916, createdAt: DateTime.utc(2026, 12, 2, 11)),
  ],
);

void main() {
  test('library round-trips through JSON', () {
    final source = SourceItem(
      id: 's1',
      title: 'Clip',
      file: 'sources/s1.mp4',
      thumbFile: 'sources/s1.jpg',
      duration: 30,
      width: 1920,
      height: 1080,
      fps: 30,
      origin: 'download',
      url: 'https://example.com/v',
      platform: 'YouTube',
      createdAt: DateTime.utc(2026, 12, 1),
    );
    final data = LibraryData(sources: [source], projects: [sampleProject()]);
    final back = LibraryData.fromJson(data.toJson());
    expect(back.sources.single.toJson(), source.toJson());
    final p = back.projects.single;
    expect(p.toJson(), sampleProject().toJson());
    expect(p.layoutFor(AspectPreset.portrait916).splitRatio, 0.4);
    expect(p.layoutFor(AspectPreset.square11), LayoutSpec.defaultFor(AspectPreset.square11));
    expect(p.events, sampleProject().events);
  });

  test('each export keeps its own cover and video frame time across library reloads', () {
    final project = sampleProject();
    final records = [
      for (final (name, time) in [('photo', null), ('frame', 3750), ('start', 0)])
        ExportRecord(
          file: 'projects/p1/exports/$name.mp4',
          aspect: project.aspect,
          createdAt: project.createdAt,
          coverFile: 'projects/p1/exports/${name}_cover.jpg',
          coverAtMs: time,
        ),
    ];
    final saved = project.copyWith(exports: records).toJson();
    final reopened = ReactionProject.fromJson(saved).exports;
    final files = records.map((r) => r.coverFile).toSet();
    expect(reopened.map((r) => r.existingCoverFile(files.contains)), records.map((r) => r.coverFile));
    expect(reopened.map((r) => r.coverAtMs), [null, 3750, 0]);
    files.remove(records.first.coverFile);
    expect(reopened.first.existingCoverFile(files.contains), isNull);
  });

  test('older exports recover only their matching adjacent JPEG and never guess a frame', () {
    final record = ExportRecord.fromJson({
      'file': 'projects/p1/exports/a.9x16.mp4',
      'createdAt': '2026-12-02T11:00:00Z',
      'aspect': 'portrait916',
    });
    final files = {'projects/p1/exports/b_cover.jpg', 'projects/p1/cover.jpg'};
    expect(record.existingCoverFile(files.contains), isNull);
    const matching = 'projects/p1/exports/a.9x16_cover.jpg';
    files.add(matching);
    expect(record.existingCoverFile(files.contains), matching);
    expect(record.coverAtMs, isNull);
  });

  test('export request matches the layout, size, fps and timeline', () {
    final project = sampleProject();
    final req = buildExportRequest(
      project: project,
      aspect: AspectPreset.portrait916,
      spec: project.layoutFor(AspectPreset.portrait916),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
    );
    expect((req.width, req.height), (1080, 1920));
    expect(req.fps, 60);
    expect(req.panes.length, 2);
    expect(req.panes[0].content, PaneContent.source);
    expect(req.panes[0].height, closeTo(0.4, 1e-9));
    expect(req.panes[1].content, PaneContent.camera);
    expect(req.sourceVolume, 0.7);
    expect(req.micVolume, 0.9);
    // Offset 0.1 s: lead-in freeze, play, freeze at 4, play from 4 to the end.
    final segs = req.segments;
    expect(segs.first.camStart, 0);
    expect(segs.last.camEnd, 12);
    expect(segs.where((s) => s.freeze).map((s) => s.sourceStart), containsAll([0.0, 4.0]));
  });

  test('photos keep their kind; libraries saved before photos load as videos', () {
    final photo = SourceItem(
      id: 's2',
      title: 'Poster',
      file: 'sources/s2.jpg',
      thumbFile: 'sources/s2.jpg',
      duration: 0,
      width: 1200,
      height: 1600,
      fps: 0,
      origin: 'photos',
      createdAt: DateTime.utc(2026, 12, 3),
      kind: 'image',
    );
    final back = SourceItem.fromJson(photo.toJson());
    expect(back.isImage, isTrue);
    expect(back.toJson(), photo.toJson());

    final old = photo.toJson()..remove('kind');
    expect(SourceItem.fromJson(old).isImage, isFalse);

    final project = ReactionProject.fromJson(sampleProject().toJson()..remove('sourceIsImage'));
    expect(project.sourceIsImage, isFalse);
  });

  test('a photo take exports the still for the whole take with no timeline', () {
    final json = sampleProject().toJson()
      ..['sourceIsImage'] = true
      ..['sourceFile'] = 'sources/s1.jpg'
      ..['sourceFps'] = 0.0
      ..['sourceDuration'] = 0.0;
    final project = ReactionProject.fromJson(json);
    expect(project.sourceIsImage, isTrue);
    expect(project.copyWith(micVolume: 0.5).sourceIsImage, isTrue);
    final req = buildExportRequest(
      project: project,
      aspect: AspectPreset.landscape169,
      spec: project.layoutFor(AspectPreset.landscape169),
      sourcePath: '/s.jpg',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
    );
    expect(req.sourceIsImage, isTrue);
    expect(req.segments, isEmpty);
    expect(req.fps, 30);
    expect((req.width, req.height), (1920, 1080));
    expect(req.panes.map((p) => p.content), containsAll([PaneContent.source, PaneContent.camera]));
  });

  test('image files are recognised by extension, case-insensitively', () {
    for (final name in ['a.jpg', 'B.JPEG', 'c.png', 'd.HEIC', 'e.heif', 'f.webp']) {
      expect(MediaImporter.isImagePath('/tmp/$name'), isTrue, reason: name);
    }
    for (final name in ['a.mp4', 'b.MOV', 'c.m4v', 'noext']) {
      expect(MediaImporter.isImagePath('/tmp/$name'), isFalse, reason: name);
    }
  });

  test('export fps is the source rate rounded, between 30 and 60', () {
    expect(exportFps(23.976), 30);
    expect(exportFps(29.97), 30);
    expect(exportFps(50), 50);
    expect(exportFps(59.94), 60);
    expect(exportFps(120), 60);
    expect(exportFps(0), 30);
    expect(exportFps(double.nan), 30);
  });

  test('the export request carries the cuts, zooms and background', () {
    final project = sampleProject().copyWith(
      edit: const TakeEdit(
        clips: [TakeClip(0, 3), TakeClip(6, 12)],
        sourceZoom: ZoomTrack([ZoomKey(1, ZoomValue(scale: 2, cx: 0.3, cy: 0.4))]),
        background: BackgroundStyle(kind: BackgroundKind.color, color: 0xFF0A84FF),
      ),
    );
    final req = buildExportRequest(
      project: project,
      aspect: AspectPreset.portrait916,
      spec: project.layoutFor(AspectPreset.portrait916),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
    );
    expect([for (final c in req.clips!) (c.camStart, c.camEnd)], [(0.0, 3.0), (6.0, 12.0)]);
    expect(req.sourceZoom!.single.scale, 2);
    expect(req.sourceZoom!.single.cx, 0.3);
    expect(req.cameraZoom, isEmpty);
    expect(req.background!.blur, isFalse);
    expect(req.background!.blue, 1);
    expect(req.segments.last.camEnd, 12, reason: 'segments stay on the take clock');

    final plain = buildExportRequest(
      project: sampleProject(),
      aspect: AspectPreset.portrait916,
      spec: sampleProject().layoutFor(AspectPreset.portrait916),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
    );
    expect([for (final c in plain.clips!) (c.camStart, c.camEnd)], [(0.0, 12.0)]);
    expect(plain.background!.blur, isTrue, reason: 'old projects keep the blurred look');
  });

  test('projects saved before editing load with an empty edit, and edits round-trip', () {
    final old = ReactionProject.fromJson(sampleProject().toJson()..remove('edit'));
    expect(old.edit, const TakeEdit());
    final edited = sampleProject().copyWith(edit: const TakeEdit(clips: [TakeClip(1, 4)]));
    expect(ReactionProject.fromJson(edited.toJson()).edit, edited.edit);
    final spaced = const LayoutSpec(spacing: 0.05);
    expect(LayoutSpec.fromJson(spaced.toJson()), spaced);
    expect(LayoutSpec.fromJson(spaced.toJson()..remove('spacing')).spacing, 0);
  });

  test('the preview draws smaller frames of the same shape', () {
    expect(previewSize(AspectPreset.portrait916), (720, 1280));
    expect(previewSize(AspectPreset.landscape169), (1280, 720));
    expect(previewSize(AspectPreset.square11), (1080, 1080));
    final (w, h) = previewSize(AspectPreset.portrait45);
    expect(w / h, closeTo(AspectPreset.portrait45.ratio, 0.01));
    expect(w.isEven && h.isEven, isTrue);
  });
}
