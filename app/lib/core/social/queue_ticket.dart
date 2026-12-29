import 'package:path/path.dart' as p;

import 'queue_catalog.dart';

enum QueueStage { waiting, running, review, done }

/// Stored in the same atomic snapshot as each provider's upload checkpoint.
/// The frozen catalog identity is separate from the editable post copy.
class QueueTicket {
  QueueTicket({
    required this.video,
    required this.at,
    required this.scheduled,
    required this.archive,
    this.instagramId,
    this.stage = QueueStage.waiting,
    this.problem,
  });

  final ReadyVideo video;
  final DateTime at;
  final bool scheduled;
  bool archive;
  final String? instagramId;
  QueueStage stage;
  String? problem;

  String get readyPath => p.dirname(p.dirname(video.path));
  bool get complete => stage == QueueStage.done;
  String get videoPath => complete && archive
      ? p.join(
          p.dirname(readyPath),
          '05 Archive',
          'Published',
          p.basename(p.dirname(video.path)),
          p.basename(video.path),
        )
      : video.path;

  Map<String, dynamic> toJson() => {
    'video': video.toJson(),
    'at': at.toUtc().toIso8601String(),
    'scheduled': scheduled,
    'archive': archive,
    'instagramId': instagramId,
    'stage': stage.name,
    'problem': problem,
  };

  factory QueueTicket.fromJson(Map<String, dynamic> j) => QueueTicket(
    video: ReadyVideo.fromJson(j['video']),
    at: DateTime.parse(j['at']).toLocal(),
    scheduled: j['scheduled'],
    archive: j['archive'],
    instagramId: j['instagramId'],
    stage: QueueStage.values.byName(j['stage']),
    problem: j['problem'],
  );
}
