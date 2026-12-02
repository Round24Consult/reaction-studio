// Pigeon definition for the composer plugin.
// Regenerate: dart run pigeon --input pigeons/composer_api.dart
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/src/messages.g.dart',
    swiftOut: 'ios/reaction_composer/Sources/reaction_composer/Messages.g.swift',
    dartPackageName: 'reaction_composer',
  ),
)
enum PaneContent { source, camera }

/// A window in the output frame. x/y/width/height are normalized (0..1, origin top-left).
class PaneSpec {
  PaneSpec({
    required this.content,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.fill,
    required this.cornerRadius,
    required this.mirror,
  });
  PaneContent content;
  double x;
  double y;
  double width;
  double height;
  bool fill;
  double cornerRadius;
  bool mirror;
}

/// A stretch of the camera timeline (seconds). Play: source runs from sourceStart.
/// Freeze: source holds the frame at sourceStart, with its audio silent.
class SegmentSpec {
  SegmentSpec({
    required this.camStart,
    required this.camEnd,
    required this.sourceStart,
    required this.freeze,
  });
  double camStart;
  double camEnd;
  double sourceStart;
  bool freeze;
}

class ExportRequest {
  ExportRequest({
    required this.sourcePath,
    required this.cameraPath,
    required this.outputPath,
    required this.width,
    required this.height,
    required this.fps,
    required this.panes,
    required this.segments,
    required this.sourceVolume,
    required this.micVolume,
    this.sourceIsImage,
  });
  String sourcePath;
  String cameraPath;
  String outputPath;
  int width;
  int height;
  int fps;
  List<PaneSpec> panes;
  List<SegmentSpec> segments;
  double sourceVolume;
  double micVolume;

  /// The source is a still image (a photo) shown for the whole take, with no sound.
  bool? sourceIsImage;
}

class MediaInfo {
  MediaInfo({
    required this.durationSec,
    required this.width,
    required this.height,
    required this.fps,
    required this.hasAudio,
  });
  double durationSec;
  int width;
  int height;
  double fps;
  bool hasAudio;
}

@HostApi()
abstract class ComposerHostApi {
  /// Exports the reaction and returns the output path.
  @async
  String exportVideo(String jobId, ExportRequest request);

  void cancelExport(String jobId);

  @async
  MediaInfo probe(String path);

  /// Writes a JPEG frame at [atSec] to [outputPath] and returns it.
  @async
  String thumbnail(String path, double atSec, String outputPath);

  /// Writes the image at [path] (JPEG, HEIC, PNG...) to [outputPath] as an upright JPEG whose
  /// longer side is at most [maxSide], and returns its size.
  @async
  MediaInfo importImage(String path, String outputPath, int maxSide);

  /// playAndRecord + defaultToSpeaker + allowBluetoothA2DP + mixWithOthers.
  void configureRecordingAudioSession();

  /// True when audio goes to headphones (wired, USB or Bluetooth) rather than the speaker.
  bool isHeadphonesConnected();
}

@FlutterApi()
abstract class ComposerFlutterApi {
  void onExportProgress(String jobId, double progress);
}
