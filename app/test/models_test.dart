import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/core/services/library_store.dart';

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

  test('export fps is the source rate rounded, between 30 and 60', () {
    expect(exportFps(23.976), 30);
    expect(exportFps(29.97), 30);
    expect(exportFps(50), 50);
    expect(exportFps(59.94), 60);
    expect(exportFps(120), 60);
    expect(exportFps(0), 30);
    expect(exportFps(double.nan), 30);
  });
}
