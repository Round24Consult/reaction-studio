/// Native reaction video export (iOS: AVFoundation + Core Image).
library;

import 'dart:async';

import 'src/messages.g.dart';

export 'src/messages.g.dart'
    show
        AdjustSpec,
        AudioClipSpec,
        BackgroundSpec,
        CaptionCueSpec,
        CaptionStyleKind,
        CaptionWordSpec,
        CaptionsSpec,
        ClipSpec,
        DuckSpec,
        EffectKindSpec,
        EffectSpec,
        ExportRequest,
        MediaInfo,
        MomentSpec,
        OverlayKind,
        OverlaySpec,
        OverlayTextStyle,
        PaneContent,
        PaneSpec,
        PostDraftSpec,
        SegmentSpec,
        TakeAnalysisSpec,
        TransitionKindSpec,
        VoiceSpec,
        WhistleSpec,
        ZoomKeySpec;

/// Where a live preview is: output-clock seconds.
class PreviewState {
  const PreviewState({required this.position, required this.duration, required this.playing});

  final double position;
  final double duration;
  final bool playing;
}

class ReactionComposer implements ComposerFlutterApi {
  ReactionComposer._() {
    ComposerFlutterApi.setUp(this);
  }

  static final ReactionComposer instance = ReactionComposer._();

  final ComposerHostApi _host = ComposerHostApi();
  final StreamController<(String, double)> _progress =
      StreamController<(String, double)>.broadcast();
  final StreamController<(int, PreviewState)> _previewStates =
      StreamController<(int, PreviewState)>.broadcast();

  /// Export progress (0..1) for one job.
  Stream<double> progressFor(String jobId) =>
      _progress.stream.where((e) => e.$1 == jobId).map((e) => e.$2);

  @override
  void onExportProgress(String jobId, double progress) =>
      _progress.add((jobId, progress));

  @override
  void onPreviewState(int previewId, double positionSec, double durationSec, bool playing) =>
      _previewStates.add((
        previewId,
        PreviewState(position: positionSec, duration: durationSec, playing: playing),
      ));

  /// Exports the reaction and returns the output path. Throws a PlatformException with
  /// code 'cancelled' if [cancelExport] was called.
  Future<String> exportVideo(String jobId, ExportRequest request) =>
      _host.exportVideo(jobId, request);

  Future<void> cancelExport(String jobId) => _host.cancelExport(jobId);

  Future<MediaInfo> probe(String path) => _host.probe(path);

  Future<String> thumbnail(String path, double atSec, String outputPath) =>
      _host.thumbnail(path, atSec, outputPath);

  /// Small JPEG frames at [times] (seconds) in [outputDir]; reuses ones already there. A frame
  /// that couldn't be made is an empty string.
  Future<List<String>> thumbnails(
    String path,
    List<double> times,
    String outputDir, {
    int maxSide = 160,
  }) => _host.thumbnails(path, times, outputDir, maxSide);

  // Live preview: the export's own compositor, drawn into a texture (show it with Texture).

  /// Starts a paused preview and returns its texture id.
  Future<int> createPreview(ExportRequest request) => _host.createPreview(request);

  /// Layout, zoom, background and volume changes apply at once. Set [rebuild] when the
  /// timing changed (cuts, sync, output shape); the preview then reloads at [position].
  Future<void> updatePreview(
    int previewId,
    ExportRequest request, {
    bool rebuild = false,
    double position = 0,
  }) => _host.updatePreview(previewId, request, rebuild, position);

  Future<void> previewPlay(int previewId) => _host.previewPlay(previewId);

  Future<void> previewPause(int previewId) => _host.previewPause(previewId);

  Future<void> previewSeek(int previewId, double position) =>
      _host.previewSeek(previewId, position);

  Future<void> disposePreview(int previewId) => _host.disposePreview(previewId);

  /// The words spoken in [path], with their times, transcribed on this device. Throws a
  /// PlatformException (codes not_allowed, unsupported_language, no_sound, failed).
  Future<List<CaptionWordSpec>> transcribe(String path, {String? localeId}) =>
      _host.transcribe(path, localeId);

  Stream<PreviewState> previewStates(int previewId) =>
      _previewStates.stream.where((e) => e.$1 == previewId).map((e) => e.$2);

  /// Writes the image at [path] to [outputPath] as an upright JPEG (longer side at most
  /// [maxSide]) and returns its size.
  Future<MediaInfo> importImage(String path, String outputPath, {int maxSide = 2560}) =>
      _host.importImage(path, outputPath, maxSide);

  Future<void> scrollText(List<String> tiles, String guide, String outputPath, double startY, double endY, double seconds) =>
      _host.scrollText(tiles, guide, outputPath, startY, endY, seconds);

  Future<void> configureRecordingAudioSession() =>
      _host.configureRecordingAudioSession();

  Future<bool> isHeadphonesConnected() => _host.isHeadphonesConnected();

  // Sound for the audio lane, all on-device.

  /// Writes the sound of a video or audio file to [outputPath] (.m4a) and returns its length.
  /// Throws a PlatformException (codes no_sound, failed).
  Future<double> extractAudio(String path, String outputPath) => _host.extractAudio(path, outputPath);

  /// [duration] seconds of the sound of [path] from [start], as an .m4a; returns its length.
  Future<double> extractAudioRange(String path, String outputPath, double start, double duration) =>
      _host.extractAudioRange(path, outputPath, start, duration);

  /// Length of the sound in [path], in seconds.
  Future<double> audioDuration(String path) => _host.audioDuration(path);

  /// The device's speech voices, best first.
  Future<List<VoiceSpec>> speechVoices() => _host.speechVoices();

  /// Speaks [text] into [outputPath] (.caf) and returns its length. [rate]: 0.5 slow, 1 normal,
  /// 1.5 fast.
  Future<double> speak(String text, String outputPath, {String? voiceId, double rate = 1}) =>
      _host.speak(text, voiceId, rate, outputPath);

  /// Records the microphone into [outputPath] (.m4a). Throws a PlatformException (codes
  /// not_allowed, failed).
  Future<void> startVoiceRecording(String outputPath) => _host.startVoiceRecording(outputPath);

  /// Stops recording; returns the recording's length in seconds.
  Future<double> stopVoiceRecording() => _host.stopVoiceRecording();

  Future<void> previewSetMuted(int previewId, bool muted) => _host.previewSetMuted(previewId, muted);

  /// "available", or why Apple Intelligence can't write on this device.
  Future<String> postWriterStatus() => _host.postWriterStatus();

  /// A post's title, caption and hashtags from what was said, written on the device. Throws a
  /// PlatformException (codes unavailable, failed).
  Future<PostDraftSpec> writePost(String transcript, String videoTitle) => _host.writePost(transcript, videoTitle);

  /// Loudness over time and where the take at [path] sounds like laughing or excitement.
  Future<TakeAnalysisSpec> analyzeTake(String path) => _host.analyzeTake(path);

  Future<List<WhistleSpec>> scanWhistles(String path) => _host.scanWhistles(path);

  Future<void> enhanceWhistles(String path, String outputPath, List<WhistleSpec> phrases, String preset) =>
      _host.enhanceWhistles(path, outputPath, phrases, preset);

  Future<double> renderAudio(ExportRequest request, String outputPath) => _host.renderAudio(request, outputPath);

  Future<TakeAnalysisSpec> inspectAudio(String path, {String? referencePath}) =>
      _host.inspectAudio(path, referencePath);


  /// [texts] translated on the device into [to] ("es"...). Throws a PlatformException (codes
  /// needs_download, unsupported, unavailable, failed).
  Future<List<String>> translateTexts(List<String> texts, String to, {String? from}) =>
      _host.translateTexts(texts, from, to);

  /// The finished video's frame at [atSec] (output clock) as a JPEG at [request]'s size.
  Future<String> renderFrame(ExportRequest request, double atSec, String outputPath) =>
      _host.renderFrame(request, atSec, outputPath);

  /// Settings that improve the picture at [atSec] of [path]; [face] also lights a dark face.
  Future<AdjustSpec> suggestAdjust(String path, double atSec, {bool face = false}) =>
      _host.suggestAdjust(path, atSec, face);
}
