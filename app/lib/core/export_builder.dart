import 'package:reaction_composer/reaction_composer.dart';

import 'layout_math.dart';
import 'models/audio_items.dart';
import 'models/export_preset.dart';
import 'models/layout_spec.dart';
import 'models/overlays.dart';
import 'models/reaction_project.dart';
import 'models/take_edit.dart';
import 'source_timing.dart';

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
  String Function(String relative)? resolve,
}) {
  final edit = project.edit;
  final captions = edit.captions;
  final stems = edit.stems;
  final separated = stems != null && stems.enabled && project.hasSourceVideo;
  final duckMusic = edit.audio.any((a) => a.duck);
  final speech = captions.duck || duckMusic ? commentaryIntervals(project) : const <(double, double)>[];
  // A photo has no timeline: it is shown for the whole take.
  final segments = sourceSegments(project);
  final clips = effectiveClips(edit.clips, project.cameraDuration);
  String abs(String file) => resolve?.call(file) ?? file;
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
        SegmentSpec(
          camStart: s.camStart,
          camEnd: s.camEnd,
          sourceStart: s.sourceStart,
          freeze: s.freeze,
          speed: s.speed == 1 ? null : s.speed,
        ),
    ],
    sourceVolume: project.sourceVolume,
    sourceAudioPaths: separated ? stems.files.map(abs).toList() : null,
    sourceAudioGains: separated ? stems.gains : null,
    micVolume: project.micVolume,
    sourceIsImage: project.sourceIsImage,
    clips: [for (final c in clips) ClipSpec(camStart: c.start, camEnd: c.end)],
    background: BackgroundSpec(
      red: project.edit.background.red,
      green: project.edit.background.green,
      blue: project.edit.background.blue,
      blur: project.edit.background.kind == BackgroundKind.blur,
    ),
    sourceZoom: _zoomKeys(project.edit.sourceZoom),
    cameraZoom: _zoomKeys(project.edit.cameraZoom),
    overlays: [
      for (final o in edit.overlays)
        OverlaySpec(
          id: o.id,
          kind: switch (o.type) {
            OverlayType.text => OverlayKind.text,
            OverlayType.image => OverlayKind.image,
            OverlayType.video => OverlayKind.video,
          },
          start: o.start,
          end: o.end,
          cx: o.cx,
          cy: o.cy,
          size: o.size,
          opacity: o.opacity,
          text: o.text,
          textStyle: switch (o.textLook) {
            TextLook.plain => OverlayTextStyle.plain,
            TextLook.box => OverlayTextStyle.box,
            TextLook.outline => OverlayTextStyle.outline,
          },
          color: o.color,
          path: o.file.isEmpty ? '' : abs(o.file),
        ),
    ],
    captions: captions.show && captions.cues.isNotEmpty
        ? CaptionsSpec(
            cues: [
              for (final c in captions.cues)
                CaptionCueSpec(
                  start: c.start,
                  end: c.end,
                  text: c.text,
                  words: [
                    for (final w in c.words) CaptionWordSpec(text: w.text, start: w.start, end: w.end),
                  ],
                ),
            ],
            style: switch (captions.look) {
              CaptionLook.classic => CaptionStyleKind.classic,
              CaptionLook.bold => CaptionStyleKind.bold,
              CaptionLook.highlight => CaptionStyleKind.highlight,
            },
            cy: captions.cy,
            size: captions.size,
            highlightColor: captions.highlightColor,
          )
        : null,
    sourceAdjust: _adjust(edit.sourceAdjust),
    cameraAdjust: _adjust(edit.cameraAdjust),
    cameraCutout: edit.cameraCutout,
    duck: captions.duck && speech.isNotEmpty && project.hasSourceVideo
        ? () {
            return DuckSpec(
              starts: [for (final s in speech) s.$1],
              ends: [for (final s in speech) s.$2],
              level: captions.duckLevel,
            );
          }()
        : null,
    audioClips: [
      for (final a in edit.audio)
        for (final piece in audioPieces(a, clips))
          AudioClipSpec(
            path: abs(a.file),
            at: piece.at,
            from: piece.from,
            duration: piece.duration,
            volume: a.volume,
            fadeIn: piece.fadeIn,
            fadeOut: piece.fadeOut,
            duck: a.duck,
          ),
    ],
    musicDuck: speech.isNotEmpty && duckMusic
        ? () {
            return DuckSpec(
              starts: [for (final s in speech) s.$1],
              ends: [for (final s in speech) s.$2],
              level: kMusicDuckLevel,
            );
          }()
        : null,
    whistleDuck: project.micVolume > 0 ? edit.whistles?.duck : null,
    micAudioPath: edit.voiceFile == null ? null : abs(edit.voiceFile!),
    effects: [
      for (final e in edit.effects)
        EffectSpec(
          kind: EffectKindSpec.values.byName(e.kind.name),
          start: e.start,
          end: e.end,
          intensity: e.intensity,
        ),
    ],
    transition: TransitionKindSpec.values.byName(edit.transition.name),
    transitionDuration: edit.transitionDuration,
  );
}

/// How loud music and other background sounds stay while you talk: about 10 dB lower.
const double kMusicDuckLevel = 0.3;

AdjustSpec? _adjust(Adjust a) => a.isNone
    ? null
    : AdjustSpec(
        brightness: a.brightness,
        contrast: a.contrast,
        saturation: a.saturation,
        warmth: a.warmth,
        vibrance: a.vibrance,
        shadows: a.shadows,
        highlights: a.highlights,
        sharpen: a.sharpen,
        smooth: a.smooth,
      );

List<ZoomKeySpec> _zoomKeys(ZoomTrack track) => [
  for (final k in track.keys)
    ZoomKeySpec(t: k.t, scale: k.value.scale, cx: k.value.cx, cy: k.value.cy),
];

/// The request that draws the cover: the export's own, with the cover's title on top. Returns
/// it and the cover's time on the finished video's clock.
(ExportRequest, double) buildCoverRequest({
  required ReactionProject project,
  required AspectPreset aspect,
  required LayoutSpec spec,
  required String sourcePath,
  required String cameraPath,
  (int, int)? size,
  String Function(String relative)? resolve,
}) {
  final cover = project.edit.cover!;
  final clips = effectiveClips(project.edit.clips, project.cameraDuration);
  final at = takeToOutput(clips, cover.time);
  // A later trim can move the chosen frame to the next kept clip.
  final frameTime = outputToTake(clips, at);
  final photo = cover.photoFile;
  final title = cover.title.trim();
  final edit = photo == null ? project.edit : TakeEdit(clips: clips);
  final request = buildExportRequest(
    project: project.copyWith(
      edit: edit.copyWith(
        overlays: [
          ...edit.overlays,
          if (title.isNotEmpty)
            OverlayItem(
              id: 'cover-title',
              type: OverlayType.text,
              start: frameTime - 0.5,
              end: frameTime + 0.5,
              cy: cover.cy,
              size: cover.size,
              text: title,
              textLook: cover.boxed ? TextLook.box : TextLook.outline,
              color: cover.color,
            ),
        ],
      ),
    ),
    aspect: aspect,
    spec: spec,
    sourcePath: photo == null ? sourcePath : resolve?.call(photo) ?? photo,
    cameraPath: cameraPath,
    outputPath: '',
    size: size,
    resolve: resolve,
  );
  if (photo != null) {
    request.sourceIsImage = true;
    request.panes = [
      PaneSpec(
        content: PaneContent.source,
        x: 0,
        y: 0,
        width: 1,
        height: 1,
        fill: cover.fill,
        cornerRadius: 0,
        mirror: false,
      ),
    ];
  }
  return (request, at);
}
