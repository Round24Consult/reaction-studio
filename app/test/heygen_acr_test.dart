import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/ai/acrcloud_client.dart';
import 'package:reaction_studio/core/ai/ai_errors.dart';
import 'package:reaction_studio/core/ai/heygen_client.dart';

class Sent {
  Sent(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, dynamic> headers;
  final String body;
}

class Fake implements HttpClientAdapter {
  Fake(this.reply);
  final ResponseBody Function(RequestOptions o, int n) reply;
  final List<Sent> sent = [];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final bytes = <int>[];
    if (body != null) {
      await for (final chunk in body) {
        bytes.addAll(chunk);
      }
    }
    sent.add(Sent(o.method, o.uri, o.headers, latin1.decode(bytes)));
    return reply(o, sent.length);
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
  setUp(() => dir = Directory.systemTemp.createTempSync('ai'));
  tearDown(() => dir.deleteSync(recursive: true));

  group('HeyGen', () {
    test('makes the avatar video, waits for it and downloads it', () async {
      final fake = Fake((o, n) {
        final url = o.uri.toString();
        if (o.method == 'POST') {
          return json(200, {
            'data': {'video_id': 'v1', 'status': 'waiting'},
          });
        }
        if (url.endsWith('/v3/videos/v1')) {
          return json(200, {
            'data': n < 4
                ? {'id': 'v1', 'status': 'processing'}
                : {'id': 'v1', 'status': 'completed', 'video_url': 'https://files.heygen.ai/v1.mp4'},
          });
        }
        return ResponseBody.fromBytes(List<int>.filled(300, 1), 200);
      });
      final client = HeyGenClient(Dio()..httpClientAdapter = fake, pollEvery: Duration.zero);
      final out = '${dir.path}/a.mp4';
      await client.avatarVideo('hg', avatarId: 'lk_1', script: 'Hi there', aspect: 9 / 16, outPath: out);
      final create = fake.sent.first;
      expect(create.uri.toString(), 'https://api.heygen.com/v3/videos');
      expect(create.headers['x-api-key'], 'hg');
      final body = jsonDecode(create.body) as Map;
      expect((body['type'], body['avatar_id'], body['script'], body['aspect_ratio']), ('avatar', 'lk_1', 'Hi there', '9:16'));
      expect(File(out).lengthSync(), 300);
    });

    test('a failed video says why', () async {
      final fake = Fake((o, n) => o.method == 'POST'
          ? json(200, {
              'data': {'video_id': 'v1', 'status': 'waiting'},
            })
          : json(200, {
              'data': {'id': 'v1', 'status': 'failed', 'failure_message': 'Script too long'},
            }));
      final client = HeyGenClient(Dio()..httpClientAdapter = fake, pollEvery: Duration.zero);
      await expectLater(
        client.avatarVideo('k', avatarId: 'a', script: 's', aspect: 1, outPath: '${dir.path}/x.mp4'),
        throwsA(isA<AiException>().having((e) => e.message, 'message', contains('Script too long'))),
      );
    });

    test('a refused key points to Settings', () async {
      final fake = Fake((o, n) => json(401, {
            'error': {'code': 'unauthorized', 'message': 'Invalid API key'},
          }));
      final client = HeyGenClient(Dio()..httpClientAdapter = fake);
      await expectLater(client.checkKey('k'), throwsA(isA<AiException>().having((e) => e.needsKey, 'needsKey', isTrue)));
    });

    test('lists your avatars before the presets', () async {
      final fake = Fake((o, n) => json(200, {
            'data': [
              {'id': o.uri.queryParameters['ownership'] == 'private' ? 'mine' : 'preset', 'name': 'A'},
            ],
          }));
      final looks = await HeyGenClient(Dio()..httpClientAdapter = fake).looks('k');
      expect(looks.map((l) => (l.id, l.mine)), [('mine', true), ('preset', false)]);
    });
  });

  group('ACRCloud', () {
    const creds = AcrCredentials('identify-eu-west-1.acrcloud.com', 'ak', 'secret');

    test('keys are kept as one string and read back', () {
      expect(AcrCredentials.parse(creds.stored)!.host, 'identify-eu-west-1.acrcloud.com');
      expect(AcrCredentials.parse('https://h.acrcloud.com/|a|b')!.host, 'h.acrcloud.com');
      expect(AcrCredentials.parse('only|two'), isNull);
    });

    test('signs the request the way ACRCloud documents', () {
      final expected = base64Encode(
        Hmac(sha1, utf8.encode('secret')).convert(utf8.encode('POST\n/v1/identify\nak\naudio\n1\n1700000000')).bytes,
      );
      expect(AcrCloudClient.signature(creds, 1700000000), expected);
    });

    test('recording and top melody matches retain their own sample times', () async {
      final sample = File('${dir.path}/s.m4a')..writeAsBytesSync([1]);
      final fake = Fake(
        (o, n) => json(200, {
          'status': {'code': 0},
          'metadata': {
            if (n == 1)
              'music': [
                {'title': 'Performance'},
              ],
            'humming': [
              {
                'title': 'Composition',
                'artists': [
                  {'name': 'Singer'},
                ],
              },
              {'title': 'Lower ranked guess'},
            ],
          },
        }),
      );
      final client = AcrCloudClient(Dio()..httpClientAdapter = fake);
      final matches = await client.identifyAll(creds, sample.path, at: 30);
      expect(matches.map((m) => m.title), ['Performance', 'Composition']);
      expect(matches.first.melody, isFalse);
      expect(matches.last.melody, isTrue);
      expect(matches.last.artists, 'Singer');
      final next = await client.identify(creds, sample.path, at: 45);
      expect((next!.title, next.at, next.melody), ('Composition', 45, true));
    });

    test('a known song is named, and no result means none', () async {
      final sample = File('${dir.path}/s.m4a')..writeAsBytesSync(List<int>.filled(100, 2));
      var answer = 0;
      final fake = Fake((o, n) => json(200, answer == 0
          ? {
              'status': {'code': 0, 'msg': 'Success'},
              'metadata': {
                'music': [
                  {
                    'title': 'Song',
                    'artists': [
                      {'name': 'Band'},
                    ],
                    'album': {'name': 'LP'},
                  },
                ],
              },
            }
          : {
              'status': {'code': 1001, 'msg': 'No result'},
            }));
      final client = AcrCloudClient(Dio()..httpClientAdapter = fake);
      final match = await client.identify(creds, sample.path, at: 42, now: 1700000000);
      expect((match!.title, match.artists, match.album, match.at), ('Song', 'Band', 'LP', 42.0));
      final sent = fake.sent.single;
      expect(sent.uri.toString(), 'https://identify-eu-west-1.acrcloud.com/v1/identify');
      expect(sent.body, contains('name="access_key"'));
      expect(sent.body, contains(AcrCloudClient.signature(creds, 1700000000)));
      answer = 1;
      expect(await client.identify(creds, sample.path, at: 0), isNull);
    });

    test('a refused key points to Settings', () async {
      final sample = File('${dir.path}/s.m4a')..writeAsBytesSync([1]);
      final fake = Fake((o, n) => json(200, {
            'status': {'code': 3001, 'msg': 'Missing/Invalid Access Key'},
          }));
      await expectLater(
        AcrCloudClient(Dio()..httpClientAdapter = fake).identify(creds, sample.path, at: 0),
        throwsA(isA<AiException>().having((e) => e.needsKey, 'needsKey', isTrue)),
      );
    });
  });
}
