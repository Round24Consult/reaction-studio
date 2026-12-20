import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/ai/ai_errors.dart';
import 'package:reaction_studio/core/ai/fal_client.dart';

class Sent {
  Sent(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, dynamic> headers;
  final String body;
}

class FakeFal implements HttpClientAdapter {
  FakeFal(this.reply);
  final ResponseBody Function(RequestOptions o) reply;
  final List<Sent> sent = [];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final bytes = <int>[];
    if (body != null) {
      await for (final chunk in body) {
        bytes.addAll(chunk);
      }
    }
    sent.add(Sent(o.method, o.uri, o.headers, utf8.decode(bytes, allowMalformed: true)));
    return reply(o);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody json(int status, Object body) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('fal'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// A queue that answers IN_QUEUE once, then COMPLETED, then [result]; files download as bytes.
  FakeFal queue(Map<String, dynamic> result) {
    var checks = 0;
    return FakeFal((o) {
      final url = o.uri.toString();
      if (o.method == 'POST') {
        return json(200, {
          'request_id': 'r1',
          'status': 'IN_QUEUE',
          'status_url': 'https://queue.fal.run/m/requests/r1/status',
          'response_url': 'https://queue.fal.run/m/requests/r1',
        });
      }
      if (url.endsWith('/status')) return json(checks++ == 0 ? 202 : 200, {'status': checks == 1 ? 'IN_QUEUE' : 'COMPLETED'});
      if (url.endsWith('/requests/r1')) return json(200, result);
      return ResponseBody.fromBytes(List<int>.filled(500, 9), 200);
    });
  }

  FalClient client(FakeFal fake) => FalClient(Dio()..httpClientAdapter = fake, pollEvery: Duration.zero);

  test('Demucs submits source audio alone and downloads vocals before backing tracks', () async {
    final input = File('${dir.path}/source.m4a')..writeAsBytesSync([1, 2, 3]);
    final fake = queue({
      for (final name in ['drums', 'other', 'vocals', 'bass']) name: {'url': 'https://v3.fal.media/$name.wav'},
    });
    final result = await client(fake).separateSource('k', audio: input.path, output: dir);
    expect(fake.sent.first.uri.path, '/fal-ai/demucs');
    final body = jsonDecode(fake.sent.first.body) as Map;
    expect(body['audio_url'], 'data:audio/mp4;base64,AQID');
    expect(body['model'], 'htdemucs');
    expect(body['stems'], ['vocals', 'drums', 'bass', 'other']);
    expect(result.map((file) => file.split('/').last), ['vocals.wav', 'drums.wav', 'bass.wav', 'other.wav']);
    expect(result.every((file) => File(file).lengthSync() == 500), isTrue);
  });

  test('incomplete separation fails instead of enabling incomplete audio', () async {
    final input = File('${dir.path}/sample')..writeAsBytesSync([1]);
    await expectLater(
      client(queue({})).separateSource('k', audio: input.path, output: dir),
      throwsA(isA<AiException>()),
    );
  });

  test('a picture: submitted to the queue with the key, waited for, and downloaded', () async {
    final fake = queue({
      'images': [
        {'url': 'https://v3.fal.media/files/a.png', 'content_type': 'image/png'},
      ],
    });
    final out = '${dir.path}/a.png';
    await client(fake).image('id:secret', prompt: 'a cat in sunglasses', aspect: 9 / 16, outPath: out);
    final submit = fake.sent.first;
    expect(submit.uri.toString(), 'https://queue.fal.run/fal-ai/flux/schnell');
    expect(submit.headers['Authorization'], 'Key id:secret');
    final body = jsonDecode(submit.body) as Map;
    expect((body['prompt'], body['image_size']), ('a cat in sunglasses', 'portrait_16_9'));
    expect(fake.sent.where((s) => s.uri.path.endsWith('/status')), hasLength(2));
    expect(fake.sent.last.uri.toString(), 'https://v3.fal.media/files/a.png');
    expect(File(out).lengthSync(), 500);
  });

  test('editing sends the picture inline and the instruction', () async {
    final input = File('${dir.path}/in.jpg')..writeAsBytesSync([1, 2, 3]);
    final fake = queue({
      'images': [
        {'url': 'https://v3.fal.media/files/b.png'},
      ],
    });
    await client(fake).edit('k', inPath: input.path, prompt: 'make the sky purple', outPath: '${dir.path}/b.png');
    final body = jsonDecode(fake.sent.first.body) as Map;
    expect(fake.sent.first.uri.path, '/fal-ai/flux-pro/kontext');
    expect(body['image_url'], 'data:image/jpeg;base64,AQID');
    expect(body['prompt'], 'make the sky purple');
  });

  test('video picks the nearest shape, clamps the length and starts from a frame when given', () async {
    final frame = File('${dir.path}/f.jpg')..writeAsBytesSync([1]);
    final fake = queue({
      'video': {'url': 'https://v3.fal.media/files/c.mp4'},
    });
    await client(fake).video('k', prompt: 'confetti', aspect: 9 / 16, seconds: 30, fromImage: frame.path, outPath: '${dir.path}/c.mp4');
    final body = jsonDecode(fake.sent.first.body) as Map;
    expect(fake.sent.first.uri.path, '/bytedance/seedance-2.0/image-to-video');
    expect((body['aspect_ratio'], body['duration'], body['resolution']), ('9:16', '15', '720p'));
    expect(body['image_url'], startsWith('data:image/jpeg;base64,'));
  });

  test('shapes and sizes', () {
    expect(FalClient.nearestRatio(4 / 5, const ['1:1', '3:4', '9:16']), '3:4');
    expect(FalClient.imageSize(16 / 9), 'landscape_16_9');
    expect(FalClient.imageSize(1), 'square_hd');
  });

  group('errors say what to do', () {
    Future<AiException> failWith(int status, Object body) async {
      final fake = FakeFal((_) => json(status, body));
      try {
        await client(fake).image('k', prompt: 'p', aspect: 1, outPath: '${dir.path}/x.png');
      } on AiException catch (e) {
        return e;
      }
      fail('no error');
    }

    test('a refused key points to Settings', () async {
      final e = await failWith(401, {'detail': 'Invalid authentication'});
      expect(e.needsKey, isTrue);
    });

    test('an empty balance is not called a bad key', () async {
      final e = await failWith(403, {'detail': 'User is locked. Reason: Exhausted balance.'});
      expect(e.message, contains('balance'));
      expect(e.needsKey, isFalse);
    });

    test("the model's own reason for a bad input", () async {
      final e = await failWith(422, {
        'detail': [
          {'loc': ['body', 'prompt'], 'msg': 'field required', 'type': 'missing'},
        ],
      });
      expect(e.message, 'fal.ai: field required');
    });
  });
}
