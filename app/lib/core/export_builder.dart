import 'package:reaction_composer/reaction_composer.dart';

import 'layout_math.dart';
import 'models/export_preset.dart';
import 'models/layout_spec.dart';
import 'models/reaction_project.dart';
import 'timeline.dart';

/// Output frame rate: the source's rate rounded, between 30 and 60.
int exportFps(double sourceFps) {
  if (sourceFps.isNaN || sourceFps <= 0) return 30;
  return sourceFps.round().clamp(30, 60);
}

/// Builds the native export request for one output shape.
ExportRequest buildExportRequest({
  required ReactionProject project,
  required AspectPreset aspect,
  required LayoutSpec spec,
  required String sourcePath,
  required String cameraPath,
  required String outputPath,
}) {
  // A photo has no timeline: it is shown for the whole take.
  final segments = project.sourceIsImage
      ? const <Segment>[]
      : buildSegments(
          project.events,
          cameraDuration: project.cameraDuration,
          sourceDuration: project.sourceDuration,
          offset: project.syncOffset,
        );
  final panes = computePanes(spec, canvasAspect: aspect.ratio, sourceAspect: project.sourceAspect);
  return ExportRequest(
    sourcePath: sourcePath,
    cameraPath: cameraPath,
    outputPath: outputPath,
    width: aspect.width,
    height: aspect.height,
    fps: project.sourceIsImage ? 30 : exportFps(project.sourceFps),
    panes: [
      for (final p in panes)
        PaneSpec(
          content: p.kind == PaneKind.camera ? PaneContent.camera : PaneContent.source,
          x: p.rect.x,
          y: p.rect.y,
          width: p.rect.w,
          height: p.rect.h,
          fill: p.fill,
          cornerRadius: p.cornerRadius,
          mirror: p.mirror,
        ),
    ],
    segments: [
      for (final s in segments)
        SegmentSpec(camStart: s.camStart, camEnd: s.camEnd, sourceStart: s.sourceStart, freeze: s.freeze),
    ],
    sourceVolume: project.sourceVolume,
    micVolume: project.micVolume,
    sourceIsImage: project.sourceIsImage,
  );
}
