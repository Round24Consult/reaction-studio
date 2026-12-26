import 'package:reaction_composer/reaction_composer.dart';

import '../../core/models/export_preset.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/reaction_project.dart';
import '../../core/models/source_item.dart';
import '../../core/models/take_edit.dart';
import '../../core/models/timeline_event.dart';
import '../common/format.dart';

/// A take without a source uses the same single-track representation as an
/// imported clip. A reaction keeps its source editable, including silent lyrics.
/// No private prompter data goes into either kind of project.
ReactionProject studioTake({
  required String id,
  required SourceItem? source,
  required String cameraFile,
  required MediaInfo camera,
  required AspectPreset aspect,
  required LayoutSpec layout,
  required List<TimelineEvent> events,
  required TakeEdit edit,
  String? thumbFile,
}) {
  final now = DateTime.now();
  final cameraOnly = source == null || layout.type == LayoutType.cameraOnly;
  return ReactionProject(
    id: id,
    createdAt: now,
    sourceId: source?.id ?? id,
    sourceFile: source?.file ?? cameraFile,
    sourceTitle: source?.title ?? 'Camera, ${formatDate(now)}',
    sourceDuration: source?.duration ?? camera.durationSec,
    sourceWidth: source?.width ?? camera.width,
    sourceHeight: source?.height ?? camera.height,
    sourceFps: source?.fps ?? camera.fps,
    cameraFile: cameraFile,
    cameraDuration: camera.durationSec,
    events: source == null ? const [] : events,
    aspect: aspect,
    // Changing output shape alone must never reveal hidden lyrics.
    layouts: cameraOnly
        ? {for (final a in AspectPreset.values) a: layout.copyWith(type: LayoutType.cameraOnly)}
        : {aspect: layout},
    thumbFile: thumbFile,
    standalone: source == null,
    sourceIsImage: source?.isImage ?? false,
    sourceVolume: cameraOnly || source.isLyrics ? 0 : 0.8,
    edit: source == null ? const TakeEdit() : edit,
  );
}
