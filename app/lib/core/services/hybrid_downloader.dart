import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import 'device_engine.dart';
import 'download_api.dart';

/// Where a video was (or will be) downloaded.
enum DownloadRoute { device, server }

class HybridResolve {
  const HybridResolve(this.video, this.route, {this.deviceError});

  final ResolvedVideo video;
  final DownloadRoute route;

  /// Why the iPhone could not handle the link, when the server took over.
  final String? deviceError;
}

class HybridDownload {
  const HybridDownload(this.path, this.route, {this.deviceError});

  /// A video file in a temporary folder, ready to import.
  final String path;
  final DownloadRoute route;
  final String? deviceError;
}

/// Lets the screen stop a download on either route.
class DownloadCancel {
  bool _cancelled = false;
  String? deviceJobId;
  String? serverJobId;
  final CancelToken dio = CancelToken();
  final List<Future<void> Function()> _hooks = [];

  bool get isCancelled => _cancelled;

  void onCancel(Future<void> Function() hook) => _hooks.add(hook);

  Future<void> cancel() async {
    _cancelled = true;
    dio.cancel();
    for (final hook in _hooks) {
      try {
        await hook();
      } catch (_) {}
    }
  }
}

/// Downloads on the iPhone first (its own connection works for YouTube and Instagram, which
/// block data centres) and falls back to the download server when the phone cannot do it.
class HybridDownloader {
  HybridDownloader({
    required this.device,
    required this.server,
    required this.useDevice,
    required this.hasServer,
    this.deviceAvailable,
    this.tempDir,
    this.serverPatience = const Duration(seconds: 90),
  });

  final DeviceEngine device;
  final DownloadApi server;
  final bool useDevice;
  final bool hasServer;

  /// Overrides DeviceEngine.isAvailable (for tests).
  final bool? deviceAvailable;
  final Future<Directory> Function()? tempDir;

  /// How long the server may go without answering while it works on a download.
  final Duration serverPatience;

  bool get _tryDevice => useDevice && (deviceAvailable ?? DeviceEngine.isAvailable);

  Future<HybridResolve> resolve(String url) async {
    String? deviceError;
    if (_tryDevice) {
      try {
        final video = await device.resolve(url).timeout(const Duration(seconds: 90));
        return HybridResolve(video, DownloadRoute.device);
      } on DeviceEngineException catch (e) {
        deviceError = e.message;
      } on TimeoutException {
        deviceError = 'Looking up the link on this iPhone took too long';
      }
    }
    if (!hasServer) {
      throw DownloadApiException(
        deviceError ??
            'Turn on "Download on this iPhone" or add your download server in Settings.',
      );
    }
    final video = await server.resolve(url);
    return HybridResolve(video, DownloadRoute.server, deviceError: deviceError);
  }

  /// Downloads [video] at [quality]. [onProgress] gets 0..1 and a short stage label.
  Future<HybridDownload> download(
    ResolvedVideo video,
    String quality,
    DownloadRoute route, {
    required void Function(double progress, String stage) onProgress,
    required DownloadCancel cancel,
  }) async {
    String? deviceError;
    if (route == DownloadRoute.device && _tryDevice) {
      try {
        final path = await _onDevice(video, quality, onProgress, cancel);
        return HybridDownload(path, DownloadRoute.device);
      } on DeviceEngineException catch (e) {
        if (e.cancelled || cancel.isCancelled) rethrow;
        if (!hasServer) rethrow;
        deviceError = e.message;
        onProgress(0, 'This iPhone could not download it, trying your server');
      }
    }
    if (!hasServer) {
      throw DownloadApiException('Add your download server in Settings to download this video.');
    }
    final path = await _onServer(video, quality, onProgress, cancel);
    return HybridDownload(path, DownloadRoute.server, deviceError: deviceError);
  }

  Future<String> _onDevice(
    ResolvedVideo video,
    String quality,
    void Function(double, String) onProgress,
    DownloadCancel cancel,
  ) async {
    final jobId = 'device-${DateTime.now().microsecondsSinceEpoch}';
    cancel.deviceJobId = jobId;
    cancel.onCancel(() => device.cancel(jobId));
    onProgress(0, 'Starting on this iPhone');
    final poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      try {
        final s = await device.progress(jobId);
        if (s.state == JobState.downloading) onProgress(s.progress * 0.95, s.stage);
      } catch (_) {}
    });
    try {
      final result = await device.download(video.url, quality, jobId);
      onProgress(1, 'Done');
      return result.path;
    } finally {
      poll.cancel();
    }
  }

  Future<String> _onServer(
    ResolvedVideo video,
    String quality,
    void Function(double, String) onProgress,
    DownloadCancel cancel,
  ) async {
    final jobId = await server.startDownload(video.url, quality);
    cancel.serverJobId = jobId;
    cancel.onCancel(() => server.delete(jobId));
    JobStatus? status;
    // A small host can miss a few requests while it is busy or restarting, so keep asking for a
    // while before giving up.
    final unanswered = Stopwatch();
    while (status == null || (status.state != JobState.done && status.state != JobState.error)) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (cancel.isCancelled) throw DownloadApiException('Cancelled.');
      try {
        status = await server.status(jobId);
        unanswered
          ..stop()
          ..reset();
      } on DownloadApiException catch (e) {
        if (e.statusCode == 404) {
          // The server forgot the job: it restarted, for example after running out of memory.
          throw DownloadApiException(
            'Your server restarted while it was preparing this video, so the download was lost. '
            'Try again, or choose a lower quality.',
            statusCode: 404,
          );
        }
        if (!e.transient || unanswered.elapsed > serverPatience) rethrow;
        unanswered.start();
        continue;
      }
      onProgress(status.progress * 0.8, status.stage.isEmpty ? 'Downloading on your server' : status.stage);
    }
    if (status.state == JobState.error) {
      throw DownloadApiException(status.error ?? 'The download failed.');
    }
    final dir = await (tempDir ?? _systemTemp)();
    final target = p.join(dir.path, '$jobId.mp4');
    await server.fetchFile(
      jobId,
      target,
      cancelToken: cancel.dio,
      onProgress: (got, total) {
        if (total > 0) onProgress(0.8 + 0.2 * got / total, 'Copying to your iPhone');
      },
    );
    unawaited(server.delete(jobId).catchError((_) {}));
    onProgress(1, 'Done');
    return target;
  }

  static Future<Directory> _systemTemp() async => Directory.systemTemp;
}
