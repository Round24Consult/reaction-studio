import 'export_preset.dart';
import 'layout_spec.dart';
import 'take_edit.dart';
import 'timeline_event.dart';

class ExportRecord {
  const ExportRecord({
    required this.file,
    required this.aspect,
    required this.createdAt,
  });

  /// Relative to the documents folder.
  final String file;
  final AspectPreset aspect;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'file': file,
    'aspect': aspect.name,
    'createdAt': createdAt.toIso8601String(),
  };

  factory ExportRecord.fromJson(Map<String, dynamic> j) => ExportRecord(
    file: j['file'] as String,
    aspect: AspectPreset.fromName(j['aspect'] as String?),
    createdAt: DateTime.parse(j['createdAt'] as String),
  );
}

/// One recorded take: the camera file, the source it reacted to, the play/pause timeline,
/// and the export settings (layout per output shape, volumes, sync).
class ReactionProject {
  const ReactionProject({
    required this.id,
    required this.createdAt,
    required this.sourceId,
    required this.sourceFile,
    required this.sourceTitle,
    required this.sourceDuration,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.sourceFps,
    required this.cameraFile,
    required this.cameraDuration,
    required this.events,
    required this.aspect,
    required this.layouts,
    this.sourceVolume = 0.8,
    this.micVolume = 1.0,
    this.syncOffset = 0,
    this.exports = const [],
    this.thumbFile,
    this.sourceIsImage = false,
    this.edit = const TakeEdit(),
  });

  final String id;
  final DateTime createdAt;
  final String sourceId;
  final String sourceFile;
  final String sourceTitle;
  final double sourceDuration;
  final int sourceWidth;
  final int sourceHeight;
  final double sourceFps;
  final String cameraFile;
  final double cameraDuration;

  /// Calibrated to the camera file's clock.
  final List<TimelineEvent> events;

  /// Last output shape used.
  final AspectPreset aspect;
  final Map<AspectPreset, LayoutSpec> layouts;
  final double sourceVolume;
  final double micVolume;

  /// Seconds; positive plays the source later relative to the camera.
  final double syncOffset;
  final List<ExportRecord> exports;
  final String? thumbFile;

  /// The source is a photo: shown for the whole take, no timeline and no sound.
  final bool sourceIsImage;

  /// Cuts, zooms and background, for every output shape.
  final TakeEdit edit;

  double get sourceAspect =>
      (sourceWidth > 0 && sourceHeight > 0) ? sourceWidth / sourceHeight : 16 / 9;

  LayoutSpec layoutFor(AspectPreset a) => layouts[a] ?? LayoutSpec.defaultFor(a);

  ReactionProject copyWith({
    AspectPreset? aspect,
    Map<AspectPreset, LayoutSpec>? layouts,
    double? sourceVolume,
    double? micVolume,
    double? syncOffset,
    List<ExportRecord>? exports,
    String? thumbFile,
    TakeEdit? edit,
  }) => ReactionProject(
    id: id,
    createdAt: createdAt,
    sourceId: sourceId,
    sourceFile: sourceFile,
    sourceTitle: sourceTitle,
    sourceDuration: sourceDuration,
    sourceWidth: sourceWidth,
    sourceHeight: sourceHeight,
    sourceFps: sourceFps,
    cameraFile: cameraFile,
    cameraDuration: cameraDuration,
    events: events,
    aspect: aspect ?? this.aspect,
    layouts: layouts ?? this.layouts,
    sourceVolume: sourceVolume ?? this.sourceVolume,
    micVolume: micVolume ?? this.micVolume,
    syncOffset: syncOffset ?? this.syncOffset,
    exports: exports ?? this.exports,
    thumbFile: thumbFile ?? this.thumbFile,
    sourceIsImage: sourceIsImage,
    edit: edit ?? this.edit,
  );

  ReactionProject withLayout(AspectPreset a, LayoutSpec spec) =>
      copyWith(aspect: a, layouts: {...layouts, a: spec});

  Map<String, dynamic> toJson() => {
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'sourceId': sourceId,
    'sourceFile': sourceFile,
    'sourceTitle': sourceTitle,
    'sourceDuration': sourceDuration,
    'sourceWidth': sourceWidth,
    'sourceHeight': sourceHeight,
    'sourceFps': sourceFps,
    'cameraFile': cameraFile,
    'cameraDuration': cameraDuration,
    'events': events.map((e) => e.toJson()).toList(),
    'aspect': aspect.name,
    'layouts': {for (final e in layouts.entries) e.key.name: e.value.toJson()},
    'sourceVolume': sourceVolume,
    'micVolume': micVolume,
    'syncOffset': syncOffset,
    'exports': exports.map((e) => e.toJson()).toList(),
    'thumbFile': thumbFile,
    'sourceIsImage': sourceIsImage,
    'edit': edit.toJson(),
  };

  factory ReactionProject.fromJson(Map<String, dynamic> j) => ReactionProject(
    id: j['id'] as String,
    createdAt: DateTime.parse(j['createdAt'] as String),
    sourceId: j['sourceId'] as String,
    sourceFile: j['sourceFile'] as String,
    sourceTitle: j['sourceTitle'] as String? ?? 'Video',
    sourceDuration: (j['sourceDuration'] as num).toDouble(),
    sourceWidth: (j['sourceWidth'] as num).toInt(),
    sourceHeight: (j['sourceHeight'] as num).toInt(),
    sourceFps: (j['sourceFps'] as num?)?.toDouble() ?? 30,
    cameraFile: j['cameraFile'] as String,
    cameraDuration: (j['cameraDuration'] as num).toDouble(),
    events: [
      for (final e in j['events'] as List) TimelineEvent.fromJson(e as Map<String, dynamic>),
    ],
    aspect: AspectPreset.fromName(j['aspect'] as String?),
    layouts: {
      for (final e in (j['layouts'] as Map<String, dynamic>? ?? {}).entries)
        AspectPreset.fromName(e.key): LayoutSpec.fromJson(e.value as Map<String, dynamic>),
    },
    sourceVolume: (j['sourceVolume'] as num?)?.toDouble() ?? 0.8,
    micVolume: (j['micVolume'] as num?)?.toDouble() ?? 1.0,
    syncOffset: (j['syncOffset'] as num?)?.toDouble() ?? 0,
    exports: [
      for (final e in j['exports'] as List? ?? const [])
        ExportRecord.fromJson(e as Map<String, dynamic>),
    ],
    thumbFile: j['thumbFile'] as String?,
    sourceIsImage: j['sourceIsImage'] as bool? ?? false,
    edit: TakeEdit.fromJson(j['edit'] as Map<String, dynamic>?),
  );
}
