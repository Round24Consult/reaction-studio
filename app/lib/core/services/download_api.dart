import 'dart:typed_data';

import 'package:dio/dio.dart';

class DownloadApiException implements Exception {
  DownloadApiException(this.message, {this.statusCode, this.transient = false});

  final String message;
  final int? statusCode;

  /// The server could not answer just then (unreachable, restarting or overloaded) and may
  /// answer if asked again.
  final bool transient;

  @override
  String toString() => message;
}

class ServerHealth {
  const ServerHealth({required this.ytDlp, required this.ffmpeg, this.jsRuntime});

  final String ytDlp;
  final bool ffmpeg;
  final String? jsRuntime;
}

class QualityOption {
  const QualityOption({required this.id, required this.label, this.height});

  final String id;
  final String label;
  final int? height;
}

class ResolvedVideo {
  const ResolvedVideo({
    required this.url,
    required this.title,
    required this.platform,
    required this.isShort,
    required this.qualities,
    this.uploader,
    this.duration,
    this.thumbnail,
    this.width,
    this.height,
  });

  final String url;
  final String title;
  final String? uploader;
  final String platform;
  final double? duration;
  final String? thumbnail;
  final int? width;
  final int? height;
  final bool isShort;
  final List<QualityOption> qualities;

  factory ResolvedVideo.fromJson(Map<String, dynamic> j) => ResolvedVideo(
    url: j['url'] as String,
    title: (j['title'] as String?) ?? 'Video',
    uploader: j['uploader'] as String?,
    platform: (j['platform'] as String?) ?? 'Video',
    duration: (j['duration'] as num?)?.toDouble(),
    thumbnail: j['thumbnail'] as String?,
    width: (j['width'] as num?)?.toInt(),
    height: (j['height'] as num?)?.toInt(),
    isShort: j['is_short'] as bool? ?? false,
    qualities: [
      for (final q in j['qualities'] as List? ?? const [])
        QualityOption(
          id: (q as Map<String, dynamic>)['id'] as String,
          label: q['label'] as String,
          height: (q['height'] as num?)?.toInt(),
        ),
    ],
  );
}

enum JobState { queued, downloading, processing, done, error }

class JobStatus {
  const JobStatus({
    required this.id,
    required this.state,
    required this.progress,
    required this.stage,
    this.title,
    this.filename,
    this.filesize,
    this.error,
  });

  final String id;
  final JobState state;
  final double progress;
  final String stage;
  final String? title;
  final String? filename;
  final int? filesize;
  final String? error;

  factory JobStatus.fromJson(Map<String, dynamic> j) => JobStatus(
    id: j['id'] as String,
    state: JobState.values.firstWhere(
      (s) => s.name == j['status'],
      orElse: () => JobState.error,
    ),
    progress: ((j['progress'] as num?) ?? 0).toDouble().clamp(0.0, 1.0),
    stage: (j['stage'] as String?) ?? '',
    title: j['title'] as String?,
    filename: j['filename'] as String?,
    filesize: (j['filesize'] as num?)?.toInt(),
    error: j['error'] as String?,
  );
}

/// Client for the download server that runs on the Mac (server/ in this repo).
class DownloadApi {
  DownloadApi({required String baseUrl, required String token, Dio? dio})
    : _baseUrl = _normalize(baseUrl),
      _dio = dio ?? Dio() {
    _dio.options
      ..baseUrl = _baseUrl
      ..connectTimeout = const Duration(seconds: 8)
      ..receiveTimeout = const Duration(minutes: 3)
      ..headers['Authorization'] = 'Bearer ${token.trim()}';
  }

  final String _baseUrl;
  final Dio _dio;

  String get baseUrl => _baseUrl;

  static String _normalize(String url) {
    var u = url.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  void _requireServer() {
    if (_baseUrl.isEmpty) {
      throw DownloadApiException(
        'Set the download server address in Settings first. It is printed when the server starts on your Mac.',
      );
    }
  }

  Future<T> _call<T>(Future<T> Function() body) async {
    _requireServer();
    try {
      return await body();
    } on DioException catch (e) {
      throw _translate(e);
    }
  }

  DownloadApiException _translate(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    String? detail;
    if (data is Map && data['detail'] != null) detail = data['detail'].toString();
    if (status == 401) {
      return DownloadApiException('The server rejected the token. Check it in Settings.', statusCode: 401);
    }
    if (status != null) {
      return DownloadApiException(
        detail ?? 'Server error ($status).',
        statusCode: status,
        transient: status == 502 || status == 503 || status == 504,
      );
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.sendTimeout:
        return DownloadApiException(
          "Can't reach the download server at $_baseUrl. Make sure it is running on your Mac and the phone is on the same Wi-Fi.",
          transient: true,
        );
      case DioExceptionType.cancel:
        return DownloadApiException('Cancelled.');
      default:
        return DownloadApiException(e.message ?? 'Network error.');
    }
  }

  /// Instagram fetches this image without the server token. Build the link
  /// from our configured HTTPS origin, never a URL supplied by the response.
  Future<String> stageCover(Uint8List jpeg) => _call(() async {
    final uri = Uri.tryParse(_baseUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.host == 'localhost' ||
        uri.host == '::1' ||
        uri.host.startsWith('127.')) {
      throw DownloadApiException('Instagram covers need a public HTTPS server.');
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '/v1/social/covers',
      data: Stream.value(jpeg),
      options: Options(
        contentType: 'image/jpeg',
        headers: {Headers.contentLengthHeader: jpeg.length},
        followRedirects: false,
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 30),
      ),
    );
    final id = response.data?['id'];
    if (id is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw DownloadApiException('Invalid cover response.');
    }
    return '$_baseUrl/v1/social/covers/$id.jpg';
  });

  /// Expiry on the server also handles an interrupted app or lost response.
  Future<void> removeCover(String link) => _call(() async {
    final id = Uri.parse(link).pathSegments.last.split('.').first;
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id) || link != '$_baseUrl/v1/social/covers/$id.jpg') {
      throw DownloadApiException('Invalid cover link.');
    }
    await _dio.delete<void>(
      '/v1/social/covers/$id',
      options: Options(followRedirects: false, receiveTimeout: const Duration(seconds: 5)),
    );
  });

  Future<ServerHealth> health() => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('/v1/health');
    final j = r.data!;
    return ServerHealth(
      ytDlp: (j['yt_dlp'] ?? '?').toString(),
      ffmpeg: j['ffmpeg'] == true,
      jsRuntime: j['js_runtime'] as String?,
    );
  });

  /// Checks the address and the token: an unknown job id answers 404 when the token is good.
  Future<ServerHealth> testConnection() async {
    final h = await health();
    try {
      await _call(() => _dio.get<dynamic>('/v1/downloads/connection-test'));
    } on DownloadApiException catch (e) {
      if (e.statusCode != 404) rethrow;
    }
    return h;
  }

  Future<ResolvedVideo> resolve(String url) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>('/v1/resolve', data: {'url': url.trim()});
    return ResolvedVideo.fromJson(r.data!);
  });

  /// Starts a download on the server and returns the job id.
  Future<String> startDownload(String url, String quality) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '/v1/downloads',
      data: {'url': url.trim(), 'quality': quality},
    );
    return r.data!['id'] as String;
  });

  Future<JobStatus> status(String jobId) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('/v1/downloads/$jobId');
    return JobStatus.fromJson(r.data!);
  });

  /// Copies the finished file from the Mac to [savePath].
  Future<void> fetchFile(
    String jobId,
    String savePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) => _call(() async {
    await _dio.download(
      '/v1/downloads/$jobId/file',
      savePath,
      onReceiveProgress: onProgress,
      cancelToken: cancelToken,
      options: Options(receiveTimeout: const Duration(minutes: 30)),
    );
  });

  Future<void> delete(String jobId) => _call(() async {
    await _dio.delete<dynamic>('/v1/downloads/$jobId');
  });

  // Social logins: the server keeps the app secrets Meta and TikTok need.

  /// Public ids and the login redirect for each platform the server is set up for.
  Future<Map<String, dynamic>> socialConfig() => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('/v1/social/config');
    return r.data!;
  });

  Future<Map<String, dynamic>> googleDesktopToken(Map<String, String> values, {bool refresh = false}) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>('/v1/social/google-desktop/${refresh ? "refresh" : "token"}', data: values);
    return r.data!;
  });

  /// Turns a Meta login code into a long-lived user token.
  Future<Map<String, dynamic>> metaToken(String code, String redirectUri) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '/v1/social/meta/token',
      data: {'code': code, 'redirect_uri': redirectUri},
    );
    return r.data!;
  });

  Future<Map<String, dynamic>> tiktokToken(String code, String redirectUri) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '/v1/social/tiktok/token',
      data: {'code': code, 'redirect_uri': redirectUri},
    );
    return r.data!;
  });

  Future<Map<String, dynamic>> tiktokRefresh(String refreshToken) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '/v1/social/tiktok/refresh',
      data: {'refresh_token': refreshToken},
    );
    return r.data!;
  });

  /// Your channels' posts and numbers, read with the logins on this iPhone, for the dashboard.
  Future<void> sendStats(Map<String, dynamic> snapshot) => _call(() async {
    await _dio.post<dynamic>('/v1/stats', data: snapshot);
  });

  /// Counts something the app did, for the admin dashboard: what happened, never what was in it.
  Future<void> reportEvent(String kind, {String? platform, bool ok = true, String? detail}) => _call(() async {
    await _dio.post<dynamic>(
      '/v1/events',
      data: {
        'kind': kind,
        'platform': ?platform,
        'ok': ok,
        if (detail != null) 'detail': detail.length > 200 ? detail.substring(0, 200) : detail,
      },
    );
  });
}
