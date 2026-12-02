import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'download_api.dart';

class DeviceEngineException implements Exception {
  DeviceEngineException(this.message, {this.cancelled = false});

  final String message;
  final bool cancelled;

  @override
  String toString() => message;
}

class DeviceDownload {
  const DeviceDownload({required this.path, required this.title, this.platform, this.url});

  /// A video file in the app's temporary folder, ready to import.
  final String path;
  final String title;
  final String? platform;
  final String? url;
}

/// The download engine that runs on the iPhone itself (embedded Python + yt-dlp, see
/// ios/Runner/DeviceEngine.swift). It downloads over the phone's own connection, which sites
/// such as YouTube and Instagram trust more than a data centre.
class DeviceEngine {
  DeviceEngine({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('reaction_studio/device_engine');

  final MethodChannel _channel;

  static bool get isAvailable => Platform.isIOS;

  Future<Map<String, dynamic>> _call(String method, [Map<String, Object?>? args]) async {
    final String? text;
    try {
      text = await _channel.invokeMethod<String>(method, args);
    } on MissingPluginException {
      throw DeviceEngineException('The on-device engine is not available on this platform.');
    } on PlatformException catch (e) {
      throw DeviceEngineException(e.message ?? 'The on-device engine failed.');
    }
    final data = jsonDecode(text ?? '{}') as Map<String, dynamic>;
    final error = data['error'];
    if (error != null) {
      throw DeviceEngineException(error.toString(), cancelled: data['cancelled'] == true);
    }
    return data;
  }

  Future<Map<String, dynamic>> version() => _call('version');

  Future<ResolvedVideo> resolve(String url) async =>
      ResolvedVideo.fromJson(await _call('resolve', {'url': url.trim()}));

  /// Downloads (and if needed merges) the video. Blocks until it is done; poll [progress].
  Future<DeviceDownload> download(String url, String quality, String jobId) async {
    final data = await _call('download', {'url': url.trim(), 'quality': quality, 'jobId': jobId});
    return DeviceDownload(
      path: data['path'] as String,
      title: (data['title'] as String?) ?? 'Video',
      platform: data['platform'] as String?,
      url: data['url'] as String?,
    );
  }

  Future<JobStatus> progress(String jobId) async {
    final data = await _call('progress', {'jobId': jobId});
    final status = data['status'] as String? ?? 'unknown';
    return JobStatus(
      id: jobId,
      state: switch (status) {
        'done' => JobState.done,
        'error' => JobState.error,
        'downloading' => JobState.downloading,
        _ => JobState.queued,
      },
      progress: ((data['progress'] as num?) ?? 0).toDouble().clamp(0.0, 1.0),
      stage: (data['stage'] as String?) ?? '',
    );
  }

  Future<void> cancel(String jobId) async {
    await _call('cancel', {'jobId': jobId});
  }
}
