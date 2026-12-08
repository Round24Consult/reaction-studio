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

/// A stretch of the take kept in the output (camera clock, seconds).
class ClipSpec {
  ClipSpec({required this.camStart, required this.camEnd});
  double camStart;
  double camEnd;
}

/// What shows where no window covers the frame, and around fitted pictures.
class BackgroundSpec {
  BackgroundSpec({required this.red, required this.green, required this.blue, required this.blur});

  /// 0..1 each.
  double red;
  double green;
  double blue;

  /// A blurred copy of the picture instead of the colour.
  bool blur;
}

/// Zoom keyframe at take time [t]: magnified [scale] times around ([cx], [cy]), normalized
/// with the origin top-left.
class ZoomKeySpec {
  ZoomKeySpec({required this.t, required this.scale, required this.cx, required this.cy});
  double t;
  double scale;
  double cx;
  double cy;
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
    this.clips,
    this.background,
    this.sourceZoom,
    this.cameraZoom,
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

  /// Stretches of the take to keep, in order. Null or empty keeps the whole take.
  List<ClipSpec>? clips;

  /// Null: a blurred copy of the picture.
  BackgroundSpec? background;

  /// Zoom keyframes for each picture, on the take clock. Null or empty: no zoom.
  List<ZoomKeySpec>? sourceZoom;
  List<ZoomKeySpec>? cameraZoom;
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

  /// Writes small JPEG frames at [times] into [outputDir] (`thumb_<ms>.jpg`, longer side at most
  /// [maxSide]) and returns their paths, in the same order.
  @async
  List<String> thumbnails(String path, List<double> times, String outputDir, int maxSide);

  // Live preview: the same compositor as the export, drawn into a Flutter texture.

  /// Starts a paused preview of [request] (its outputPath is ignored) and returns its texture id.
  @async
  int createPreview(ExportRequest request);

  /// Applies [request]. Layout, zoom, background and volume changes apply at once; set
  /// [rebuild] when the timing changed (cuts, sync, output shape), then the preview reloads
  /// and moves to [positionSec] on the output clock.
  @async
  void updatePreview(int previewId, ExportRequest request, bool rebuild, double positionSec);

  void previewPlay(int previewId);

  void previewPause(int previewId);

  /// Output-clock seconds. Rapid calls are merged, so scrubbing stays smooth.
  void previewSeek(int previewId, double positionSec);

  void disposePreview(int previewId);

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

  /// About 30 times a second while playing, and after every seek.
  void onPreviewState(int previewId, double positionSec, double durationSec, bool playing);
}
