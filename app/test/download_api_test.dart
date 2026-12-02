import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/services/download_api.dart';

/// Answers requests from a route table, records what was asked.
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.routes);

  final Map<String, (int, Object?)> routes;
  final List<RequestOptions> seen = [];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    seen.add(options);
    final key = '${options.method} ${options.uri.path}';
    final route = routes[key];
    if (route == null) {
      throw DioException.connectionError(requestOptions: options, reason: 'refused');
    }
    final (status, body) = route;
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

DownloadApi apiWith(FakeAdapter adapter, {String base = 'my-mac.local:8787/'}) {
  final dio = Dio()..httpClientAdapter = adapter;
  return DownloadApi(baseUrl: base, token: ' secret ', dio: dio);
}

void main() {
  test('normalizes the address and sends the bearer token', () async {
    final adapter = FakeAdapter({
      'GET /v1/health': (200, {'ok': true, 'yt_dlp': '2026.11.30', 'ffmpeg': true, 'js_runtime': 'deno'}),
    });
    final api = apiWith(adapter);
    expect(api.baseUrl, 'http://my-mac.local:8787');
    final h = await api.health();
    expect(h.ytDlp, '2026.11.30');
    expect(h.jsRuntime, 'deno');
    expect(adapter.seen.single.headers['Authorization'], 'Bearer secret');
  });

  test('parses resolve results', () async {
    final adapter = FakeAdapter({
      'POST /v1/resolve': (200, {
        'url': 'https://www.youtube.com/shorts/abc',
        'title': 'A short',
        'uploader': 'someone',
        'platform': 'YouTube',
        'duration': 31.5,
        'thumbnail': 'https://i.ytimg.com/x.jpg',
        'width': 1080,
        'height': 1920,
        'is_short': true,
        'qualities': [
          {'id': 'best', 'label': 'Best (1080p)', 'height': 1080},
          {'id': '720', 'label': '720p', 'height': 720},
        ],
      }),
    });
    final v = await apiWith(adapter).resolve(' https://youtube.com/shorts/abc ');
    expect(v.isShort, isTrue);
    expect(v.platform, 'YouTube');
    expect(v.qualities.map((q) => q.id), ['best', '720']);
    expect(adapter.seen.single.data, {'url': 'https://youtube.com/shorts/abc'});
  });

  test('download job lifecycle', () async {
    final adapter = FakeAdapter({
      'POST /v1/downloads': (202, {'id': 'job1', 'status': 'queued'}),
      'GET /v1/downloads/job1': (200, {
        'id': 'job1',
        'status': 'downloading',
        'progress': 0.42,
        'stage': 'Downloading video',
        'title': 'A short',
        'filename': null,
        'filesize': null,
        'error': null,
      }),
    });
    final api = apiWith(adapter);
    expect(await api.startDownload('https://x.com/a/status/1', '720'), 'job1');
    expect(adapter.seen.last.data, {'url': 'https://x.com/a/status/1', 'quality': '720'});
    final s = await api.status('job1');
    expect(s.state, JobState.downloading);
    expect(s.progress, 0.42);
    expect(s.stage, 'Downloading video');
  });

  test('server errors carry the detail message', () async {
    final adapter = FakeAdapter({
      'POST /v1/resolve': (502, {'detail': 'Unsupported URL'}),
    });
    await expectLater(
      apiWith(adapter).resolve('https://example.com'),
      throwsA(isA<DownloadApiException>().having((e) => e.message, 'message', 'Unsupported URL')),
    );
  });

  test('401 says the token is wrong', () async {
    final adapter = FakeAdapter({'POST /v1/resolve': (401, {'detail': 'bad token'})});
    await expectLater(
      apiWith(adapter).resolve('https://example.com'),
      throwsA(isA<DownloadApiException>().having((e) => e.statusCode, 'status', 401)),
    );
  });

  test('unreachable server explains Wi-Fi and the Mac', () async {
    await expectLater(
      apiWith(FakeAdapter({})).resolve('https://example.com'),
      throwsA(isA<DownloadApiException>().having((e) => e.message, 'message', contains('same Wi-Fi'))),
    );
  });

  test('missing address asks for Settings', () async {
    final api = DownloadApi(baseUrl: '  ', token: 't');
    await expectLater(
      api.resolve('https://example.com'),
      throwsA(isA<DownloadApiException>().having((e) => e.message, 'message', contains('Settings'))),
    );
  });

  test('connection test treats 404 for the probe job as a good token', () async {
    final adapter = FakeAdapter({
      'GET /v1/health': (200, {'ok': true, 'yt_dlp': 'x', 'ffmpeg': true, 'js_runtime': null}),
      'GET /v1/downloads/connection-test': (404, {'detail': 'not found'}),
    });
    final h = await apiWith(adapter).testConnection();
    expect(h.ffmpeg, isTrue);

    final bad = FakeAdapter({
      'GET /v1/health': (200, {'ok': true, 'yt_dlp': 'x', 'ffmpeg': true, 'js_runtime': null}),
      'GET /v1/downloads/connection-test': (401, {'detail': 'bad token'}),
    });
    await expectLater(apiWith(bad).testConnection(), throwsA(isA<DownloadApiException>()));
  });
}
