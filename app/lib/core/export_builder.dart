import 'package:reaction_composer/reaction_composer.dart';

import 'layout_math.dart';
import 'models/export_preset.dart';
import 'models/layout_spec.dart';
import 'models/reaction_project.dart';
import 'models/take_edit.dart';
import 'timeline.dart';

/// Output frame rate: the source's rate rounded, between 30 and 60.
int exportFps(double sourceFps) {
  if (sourceFps.isNaN || sourceFps <= 0) return 30;
  return sourceFps.round().clamp(30, 60);
}

/// Longer side of the live preview's frames; the export is full size.
const int kPreviewMaxSide = 1280;

/// The preview's frame size for [aspect]: the export's shape, at most [kPreviewMaxSide] and even.
(int, int) previewSize(AspectPreset aspect) {
  final longer = aspect.width > aspect.height ? aspect.width : aspect.height;
  final scale = longer > kPreviewMaxSide ? kPreviewMaxSide / longer : 1.0;
  int even(double v) => (v / 2).round() * 2;
  return (even(aspect.width * scale), even(aspect.height * scale));
}

/// Builds the native request for one output shape. [size] overrides the frame size (the
/// preview draws smaller frames).
ExportRequest buildExportRequest({
  required ReactionProject project,
  required AspectPreset aspect,
  required LayoutSpec spec,
  required String sourcePath,
  required String cameraPath,
  required String outputPath,
  (int, int)? size,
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
    width: size?.$1 ?? aspect.width,
    height: size?.$2 ?? aspect.height,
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
    clips: [
      for (final c in effectiveClips(project.edit.clips, project.cameraDuration))
        ClipSpec(camStart: c.start, camEnd: c.end),
    ],
    background: BackgroundSpec(
      red: project.edit.background.red,
      green: project.edit.background.green,
      blue: project.edit.background.blue,
      blur: project.edit.background.kind == BackgroundKind.blur,
    ),
    sourceZoom: _zoomKeys(project.edit.sourceZoom),
    cameraZoom: _zoomKeys(project.edit.cameraZoom),
  );
}

List<ZoomKeySpec> _zoomKeys(ZoomTrack track) => [
  for (final k in track.keys)
    ZoomKeySpec(t: k.t, scale: k.value.scale, cx: k.value.cx, cy: k.value.cy),
];
