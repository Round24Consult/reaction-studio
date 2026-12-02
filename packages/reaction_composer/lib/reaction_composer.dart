/// Native reaction video export (iOS: AVFoundation + Core Image).
library;

import 'dart:async';

import 'src/messages.g.dart';

export 'src/messages.g.dart'
    show ExportRequest, MediaInfo, PaneContent, PaneSpec, SegmentSpec;

class ReactionComposer implements ComposerFlutterApi {
  ReactionComposer._() {
    ComposerFlutterApi.setUp(this);
  }

  static final ReactionComposer instance = ReactionComposer._();

  final ComposerHostApi _host = ComposerHostApi();
  final StreamController<(String, double)> _progress =
      StreamController<(String, double)>.broadcast();

  /// Export progress (0..1) for one job.
  Stream<double> progressFor(String jobId) =>
      _progress.stream.where((e) => e.$1 == jobId).map((e) => e.$2);

  @override
  void onExportProgress(String jobId, double progress) =>
      _progress.add((jobId, progress));

  /// Exports the reaction and returns the output path. Throws a PlatformException with
  /// code 'cancelled' if [cancelExport] was called.
  Future<String> exportVideo(String jobId, ExportRequest request) =>
      _host.exportVideo(jobId, request);

  Future<void> cancelExport(String jobId) => _host.cancelExport(jobId);

  Future<MediaInfo> probe(String path) => _host.probe(path);

  Future<String> thumbnail(String path, double atSec, String outputPath) =>
      _host.thumbnail(path, atSec, outputPath);

  /// Writes the image at [path] to [outputPath] as an upright JPEG (longer side at most
  /// [maxSide]) and returns its size.
  Future<MediaInfo> importImage(String path, String outputPath, {int maxSide = 2560}) =>
      _host.importImage(path, outputPath, maxSide);

  Future<void> configureRecordingAudioSession() =>
      _host.configureRecordingAudioSession();

  Future<bool> isHeadphonesConnected() => _host.isHeadphonesConnected();
}
