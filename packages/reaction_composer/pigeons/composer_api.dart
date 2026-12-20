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

/// A stretch of the camera timeline (seconds). Play: source runs from sourceStart at [speed]
/// (null = 1). Freeze: source holds the frame at sourceStart, with its audio silent.
class SegmentSpec {
  SegmentSpec({
    required this.camStart,
    required this.camEnd,
    required this.sourceStart,
    required this.freeze,
    this.speed,
  });
  double camStart;
  double camEnd;
  double sourceStart;
  bool freeze;
  double? speed;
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

enum OverlayKind { text, image, video }

enum OverlayTextStyle { plain, box, outline }

/// Text, a picture or a video over the frame from [start] to [end] (take clock).
class OverlaySpec {
  OverlaySpec({
    required this.id,
    required this.kind,
    required this.start,
    required this.end,
    required this.cx,
    required this.cy,
    required this.size,
    required this.opacity,
    required this.text,
    required this.textStyle,
    required this.color,
    required this.path,
  });
  String id;
  OverlayKind kind;
  double start;
  double end;

  /// Centre, normalized, origin top-left.
  double cx;
  double cy;

  /// Text: font size as a share of the shorter side. Picture or video: width as a share of
  /// the frame width.
  double size;
  double opacity;
  String text;
  OverlayTextStyle textStyle;

  /// 0xRRGGBB.
  int color;

  /// Picture or video file.
  String path;
}

class CaptionWordSpec {
  CaptionWordSpec({required this.text, required this.start, required this.end});
  String text;
  double start;
  double end;
}

class CaptionCueSpec {
  CaptionCueSpec({required this.start, required this.end, required this.text, required this.words});
  double start;
  double end;
  String text;
  List<CaptionWordSpec> words;
}

enum CaptionStyleKind { classic, bold, highlight }

class CaptionsSpec {
  CaptionsSpec({
    required this.cues,
    required this.style,
    required this.cy,
    required this.size,
    required this.highlightColor,
  });
  List<CaptionCueSpec> cues;
  CaptionStyleKind style;

  /// Centre, normalized from the top.
  double cy;

  /// Font size as a share of the shorter side.
  double size;

  /// 0xRRGGBB.
  int highlightColor;
}

/// Brightness -1..1, contrast and saturation 0..2 (1 = unchanged), warmth -1..1.
class AdjustSpec {
  AdjustSpec({
    required this.brightness,
    required this.contrast,
    required this.saturation,
    required this.warmth,
    this.vibrance,
    this.shadows,
    this.highlights,
    this.sharpen,
    this.smooth,
  });
  double brightness;
  double contrast;
  double saturation;
  double warmth;

  /// 0..1 each; null means 0.
  double? vibrance;
  double? shadows;
  double? highlights;
  double? sharpen;

  /// Softer skin (Retouch).
  double? smooth;
}

/// Lowers the source to [level] of its volume between starts[i] and ends[i] (take clock).
class DuckSpec {
  DuckSpec({required this.starts, required this.ends, required this.level});
  List<double> starts;
  List<double> ends;
  double level;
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
    this.overlays,
    this.captions,
    this.sourceAdjust,
    this.cameraAdjust,
    this.cameraCutout,
    this.duck,
    this.audioClips,
    this.musicDuck,
    this.whistleDuck,
    this.micAudioPath,
    this.sourceAudioPaths,
    this.sourceAudioGains,
    this.effects,
    this.transition,
    this.transitionDuration,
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

  /// Drawn over the windows in order; captions go on top.
  List<OverlaySpec>? overlays;
  CaptionsSpec? captions;
  AdjustSpec? sourceAdjust;
  AdjustSpec? cameraAdjust;

  /// Cut the person out of the camera picture.
  bool? cameraCutout;
  DuckSpec? duck;

  /// Sounds laid over the video.
  List<AudioClipSpec>? audioClips;

  /// When you talk (take clock) and how low the sounds marked duck go then.
  DuckSpec? musicDuck;
  DuckSpec? whistleDuck;

  /// Your voice from this file (on the camera's clock) instead of the camera's own sound.
  String? micAudioPath;

  /// Optional separated tracks, on the source clock. First vocals, then backing.
  List<String>? sourceAudioPaths;
  List<double>? sourceAudioGains;
  List<EffectSpec>? effects;

  /// Null: none.
  TransitionKindSpec? transition;

  /// Seconds, centred on each cut. Null: 0.3.
  double? transitionDuration;
}

enum EffectKindSpec { flash, shake, zoomPunch, glitch, blur, mono, vignette, pulse }

/// How the picture moves across each cut between kept clips.
enum TransitionKindSpec { none, flash, fadeBlack, zoom, blur, glitch }

/// An effect over the whole frame from [start] to [end] (take clock); [intensity] 0..1.
class EffectSpec {
  EffectSpec({required this.kind, required this.start, required this.end, required this.intensity});
  EffectKindSpec kind;
  double start;
  double end;
  double intensity;
}

/// A sound on the finished video's timeline (output clock, seconds): music, a sound effect, a
/// voice-over or speech. Plays [duration] seconds of the file from [from], starting at [at].
class AudioClipSpec {
  AudioClipSpec({
    required this.path,
    required this.at,
    required this.from,
    required this.duration,
    required this.volume,
    required this.fadeIn,
    required this.fadeOut,
    required this.duck,
  });
  String path;
  double at;
  double from;
  double duration;

  /// 0..1
  double volume;
  double fadeIn;
  double fadeOut;

  /// Lowered while you talk (ExportRequest.musicDuck).
  bool duck;
}

/// One of the device's speech voices.
class VoiceSpec {
  VoiceSpec({required this.id, required this.name, required this.language, required this.quality});
  String id;
  String name;
  String language;

  /// 0 novelty (robot, bells...), 1 default, 2 enhanced, 3 premium.
  int quality;
}

/// A post's text, written from what was said.
class PostDraftSpec {
  PostDraftSpec({required this.title, required this.caption, required this.hashtags});
  String title;
  String caption;

  /// Without the # sign.
  List<String> hashtags;
}

/// A stretch where the take sounds like laughing ("laughter") or cheering, gasps and the like
/// ("excitement").
class MomentSpec {
  MomentSpec({required this.start, required this.end, required this.kind, required this.confidence});
  double start;
  double end;
  String kind;
  double confidence;
}

/// An estimated microphone phrase with one pitch sample per 40 ms (0 for gaps).
class WhistleSpec {
  WhistleSpec({required this.start,required this.end,required this.hz});
  double start;
  double end;
  List<double> hz;
}

/// How a take sounds over time.
class TakeAnalysisSpec {
  TakeAnalysisSpec({required this.step, required this.loudness, required this.moments, this.correlation, this.classified});

  /// Seconds between loudness values.
  double step;

  /// 0..1 every [step] seconds from the start.
  List<double> loudness;
  List<MomentSpec> moments;
  double? correlation;
  bool? classified;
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

  /// Transcribes the speech in [path] on this device. [localeId] null means the device's
  /// language. Errors: not_allowed, unsupported_language, no_sound, failed.
  @async
  List<CaptionWordSpec> transcribe(String path, String? localeId);

  /// Writes the image at [path] (JPEG, HEIC, PNG...) to [outputPath] as an upright JPEG whose
  /// longer side is at most [maxSide], and returns its size.
  @async
  MediaInfo importImage(String path, String outputPath, int maxSide);

  /// Turn text tiles and a fixed reading guide into a silent source movie.
  @async
  void scrollText(List<String> tiles, String guide, String outputPath, double startY, double endY, double seconds);

  /// playAndRecord + defaultToSpeaker + allowBluetoothA2DP + mixWithOthers.
  void configureRecordingAudioSession();

  /// True when audio goes to headphones (wired, USB or Bluetooth) rather than the speaker.
  bool isHeadphonesConnected();

  // Sound for the audio lane, all on-device.

  /// Writes the sound of the video or audio file at [path] to [outputPath] (.m4a) and returns
  /// its length in seconds. Errors: no_sound, failed.
  @async
  double extractAudio(String path, String outputPath);

  /// Like [extractAudio], for [duration] seconds from [start].
  @async
  double extractAudioRange(String path, String outputPath, double start, double duration);

  /// Length of the sound in [path], in seconds. Errors: no_sound.
  @async
  double audioDuration(String path);

  /// The device's speech voices, best first.
  List<VoiceSpec> speechVoices();

  /// Speaks [text] with [voiceId] (null: the device language's default) at [rate] (0.5 slow,
  /// 1 normal, 1.5 fast) into [outputPath] (.caf) and returns its length in seconds.
  @async
  double speak(String text, String? voiceId, double rate, String outputPath);

  /// Starts recording the microphone into [outputPath] (.m4a). Errors: not_allowed, failed.
  @async
  void startVoiceRecording(String outputPath);

  /// Stops recording and returns the recording's length in seconds.
  double stopVoiceRecording();

  /// Silences the preview (for recording a voice-over over it) or brings its sound back.
  void previewSetMuted(int previewId, bool muted);

  // Writing with Apple Intelligence, on-device (iOS 26+).

  /// "available", or why the on-device model can't write: unsupportedOS, notEligible,
  /// notEnabled, notReady.
  String postWriterStatus();

  /// A title, caption and hashtags from [transcript]. Errors: unavailable (message says why),
  /// failed.
  @async
  PostDraftSpec writePost(String transcript, String videoTitle);

  /// The finished video's frame at [atSec] (output clock), drawn as the export draws it, saved
  /// as a JPEG at [request]'s size to [outputPath] (its outputPath is ignored).
  @async
  String renderFrame(ExportRequest request, double atSec, String outputPath);

  /// Listens to the take at [path]: loudness over time, and where it hears laughing or excitement.
  @async
  TakeAnalysisSpec analyzeTake(String path);

  /// Renders the actual edit's mix without encoding any video.
  @async
  double renderAudio(ExportRequest request, String outputPath);

  @async
  List<WhistleSpec> scanWhistles(String path);

  @async
  void enhanceWhistles(String path, String outputPath, List<WhistleSpec> phrases, String preset);

  /// Analyze rendered audio, optionally comparing a time-aligned reference.
  @async
  TakeAnalysisSpec inspectAudio(String path, String? referencePath);

  /// [texts] translated on the device into [to] (a language code such as "es"), from [from]
  /// (null: detect it). Errors: needs_download, unsupported, unavailable, failed.
  @async
  List<String> translateTexts(List<String> texts, String? from, String to);

  /// Settings that improve the picture at [atSec] of the video at [path] (Apple's automatic
  /// adjustments). [face]: also brighten a face that sits too dark.
  @async
  AdjustSpec suggestAdjust(String path, double atSec, bool face);
}

@FlutterApi()
abstract class ComposerFlutterApi {
  void onExportProgress(String jobId, double progress);

  /// About 30 times a second while playing, and after every seek.
  void onPreviewState(int previewId, double positionSec, double durationSec, bool playing);
}
