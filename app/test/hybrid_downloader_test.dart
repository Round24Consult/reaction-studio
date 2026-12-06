import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/services/device_engine.dart';
import 'package:reaction_studio/core/services/download_api.dart';
import 'package:reaction_studio/core/services/hybrid_downloader.dart';

const _channel = MethodChannel('reaction_studio/device_engine');

Map<String, Object?> _video(String platform) => {
  'url': 'https://example.com/v',
  'title': 'Clip',
  'platform': platform,
  'is_short': false,
  'qualities': [
    {'id': 'best', 'label': 'Best (720p)', 'height': 720},
  ],
};

/// Answers the device engine channel; [replies] maps a method to its JSON reply.
List<String> fakeDevice(Map<String, Object?> replies) {
  final calls = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    _channel,
    (call) async {
      calls.add(call.method);
      final reply = replies[call.method] ?? {'status': 'downloading', 'progress': 0.5, 'stage': 'x'};
      return jsonEncode(reply);
    },
  );
  return calls;
}

class FakeServer implements HttpClientAdapter {
  final List<String> seen = [];
  bool failResolve = false;

  /// How many status requests answer 502 before the job reports done.
  int statusFailures = 0;

  /// The job is unknown, as after a restart.
  bool jobLost = false;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? s, Future<void>? c) async {
    final key = '${o.method} ${o.uri.path}';
    seen.add(key);
    Object? body;
    switch (key) {
      case 'POST /v1/resolve':
        if (failResolve) return _json(502, {'detail': 'blocked'});
        body = _video('YouTube');
      case 'POST /v1/downloads':
        return _json(202, {'id': 'j1', 'status': 'queued'});
      case 'GET /v1/downloads/j1':
        if (jobLost) return _json(404, {'detail': 'Unknown download'});
        if (statusFailures > 0) {
          statusFailures--;
          return _json(502, null);
        }
        body = {'id': 'j1', 'status': 'done', 'progress': 1.0, 'stage': 'Done'};
      case 'GET /v1/downloads/j1/file':
        return ResponseBody.fromBytes(List.filled(64, 7), 200);
      case 'DELETE /v1/downloads/j1':
        return ResponseBody.fromString('', 204);
      default:
        return _json(404, {'detail': 'nope'});
    }
    return _json(200, body);
  }

  ResponseBody _json(int status, Object? body) => ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

HybridDownloader downloader(
  FakeServer server, {
  bool useDevice = true,
  bool hasServer = true,
  Duration serverPatience = const Duration(seconds: 90),
}) {
  final dio = Dio()..httpClientAdapter = server;
  return HybridDownloader(
    device: DeviceEngine(),
    server: DownloadApi(baseUrl: 'https://react.example.com', token: 't', dio: dio),
    useDevice: useDevice,
    hasServer: hasServer,
    deviceAvailable: true,
    tempDir: () async => Directory.systemTemp.createTemp('hybrid'),
    serverPatience: serverPatience,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('uses the iPhone when it can resolve the link', () async {
    final calls = fakeDevice({'resolve': _video('Instagram')});
    final server = FakeServer();
    final r = await downloader(server).resolve('https://instagram.com/reel/x');
    expect(r.route, DownloadRoute.device);
    expect(r.video.platform, 'Instagram');
    expect(calls, ['resolve']);
    expect(server.seen, isEmpty);
  });

  test('falls back to the server and keeps the reason', () async {
    fakeDevice({
      'resolve': {'error': 'No format this iPhone can use directly'},
    });
    final server = FakeServer();
    final r = await downloader(server).resolve('https://youtube.com/watch?v=x');
    expect(r.route, DownloadRoute.server);
    expect(r.deviceError, contains('No format'));
    expect(server.seen, ['POST /v1/resolve']);
  });

  test('without a server the iPhone error is shown', () async {
    fakeDevice({
      'resolve': {'error': 'Unsupported URL'},
    });
    await expectLater(
      downloader(FakeServer(), hasServer: false).resolve('https://example.com/x'),
      throwsA(isA<DownloadApiException>().having((e) => e.message, 'message', 'Unsupported URL')),
    );
  });

  test('with on-device downloads off, the server is used directly', () async {
    final calls = fakeDevice({});
    final server = FakeServer();
    final r = await downloader(server, useDevice: false).resolve('https://x.com/a/status/1');
    expect(r.route, DownloadRoute.server);
    expect(calls, isEmpty);
  });

  test('nothing configured asks for Settings', () async {
    await expectLater(
      downloader(FakeServer(), useDevice: false, hasServer: false).resolve('https://x.com/a'),
      throwsA(isA<DownloadApiException>().having((e) => e.message, 'message', contains('Settings'))),
    );
  });

  test('downloads on the iPhone and reports progress', () async {
    fakeDevice({
      'download': {'path': '/tmp/clip.mp4', 'title': 'Clip', 'platform': 'TikTok'},
    });
    final video = ResolvedVideo.fromJson(_video('TikTok'));
    final stages = <String>[];
    final r = await downloader(FakeServer()).download(
      video,
      'best',
      DownloadRoute.device,
      cancel: DownloadCancel(),
      onProgress: (_, stage) => stages.add(stage),
    );
    expect(r.route, DownloadRoute.device);
    expect(r.path, '/tmp/clip.mp4');
    expect(stages.last, 'Done');
  });

  test('a failed iPhone download falls back to the server', () async {
    fakeDevice({
      'download': {'error': 'HTTP Error 403: Forbidden'},
    });
    final server = FakeServer();
    final video = ResolvedVideo.fromJson(_video('YouTube'));
    final r = await downloader(server).download(
      video,
      '720',
      DownloadRoute.device,
      cancel: DownloadCancel(),
      onProgress: (_, _) {},
    );
    expect(r.route, DownloadRoute.server);
    expect(r.deviceError, contains('403'));
    expect(File(r.path).lengthSync(), 64);
    expect(server.seen, containsAll(['POST /v1/downloads', 'GET /v1/downloads/j1/file']));
  });

  test('a cancelled iPhone download does not fall back', () async {
    fakeDevice({
      'download': {'error': 'Cancelled', 'cancelled': true},
    });
    final server = FakeServer();
    await expectLater(
      downloader(server).download(
        ResolvedVideo.fromJson(_video('YouTube')),
        'best',
        DownloadRoute.device,
        cancel: DownloadCancel(),
        onProgress: (_, _) {},
      ),
      throwsA(isA<DeviceEngineException>().having((e) => e.cancelled, 'cancelled', true)),
    );
    expect(server.seen, isEmpty);
  });

  test('a server download survives a few unanswered status requests', () async {
    final server = FakeServer()..statusFailures = 2;
    final r = await downloader(server).download(
      ResolvedVideo.fromJson(_video('Instagram')),
      'best',
      DownloadRoute.server,
      cancel: DownloadCancel(),
      onProgress: (_, _) {},
    );
    expect(File(r.path).lengthSync(), 64);
    expect(server.seen.where((k) => k == 'GET /v1/downloads/j1').length, 3);
  });

  test('a server that stays unreachable is reported', () async {
    final server = FakeServer()..statusFailures = 1000;
    await expectLater(
      downloader(server, serverPatience: const Duration(seconds: 2)).download(
        ResolvedVideo.fromJson(_video('Instagram')),
        'best',
        DownloadRoute.server,
        cancel: DownloadCancel(),
        onProgress: (_, _) {},
      ),
      throwsA(isA<DownloadApiException>().having((e) => e.statusCode, 'statusCode', 502)),
    );
  });

  test('a job lost in a server restart says so', () async {
    final server = FakeServer()..jobLost = true;
    await expectLater(
      downloader(server).download(
        ResolvedVideo.fromJson(_video('Instagram')),
        'best',
        DownloadRoute.server,
        cancel: DownloadCancel(),
        onProgress: (_, _) {},
      ),
      throwsA(isA<DownloadApiException>().having((e) => e.message, 'message', contains('restarted'))),
    );
  });
}
