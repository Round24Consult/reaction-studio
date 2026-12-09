import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/ai/ai_errors.dart';
import 'package:reaction_studio/core/ai/ai_services.dart';
import 'package:reaction_studio/core/ai/elevenlabs_client.dart';

class Sent {
  Sent(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, dynamic> headers;
  final String body;
}

/// Answers each request with [reply] and keeps what was sent.
class FakeEleven implements HttpClientAdapter {
  FakeEleven(this.reply);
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
    sent.add(Sent(o.method, o.uri, o.headers, latin1.decode(bytes)));
    return reply(o);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody audio([String type = 'audio/mpeg']) => ResponseBody.fromBytes(
  List<int>.filled(4096, 7),
  200,
  headers: {
    Headers.contentTypeHeader: [type],
  },
);

ResponseBody error(int status, Map<String, dynamic> body) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('eleven'));
  tearDown(() => dir.deleteSync(recursive: true));

  ElevenLabsClient client(FakeEleven fake) => ElevenLabsClient(Dio()..httpClientAdapter = fake);

  test('speech: the key in its header, the text and model in the body, the MP3 saved', () async {
    final fake = FakeEleven((_) => audio());
    final out = '${dir.path}/speech.mp3';
    await client(fake).speak('sk_test', voiceId: 'v1', text: 'Hello there', outPath: out);
    final s = fake.sent.single;
    expect(s.method, 'POST');
    expect(s.uri.path, '/v1/text-to-speech/v1');
    expect(s.uri.queryParameters['output_format'], 'mp3_44100_128');
    expect(s.headers['xi-api-key'], 'sk_test');
    expect(jsonDecode(s.body), {'text': 'Hello there', 'model_id': ElevenLabsClient.speechModel});
    expect(File(out).lengthSync(), 4096);
  });

  test('sound effects and music ask for the current models and clamp their lengths', () async {
    final fake = FakeEleven((_) => audio());
    final c = client(fake);
    await c.soundEffect('k', prompt: 'a whoosh', seconds: 60, outPath: '${dir.path}/a.mp3');
    await c.music('k', prompt: 'lo-fi beat', seconds: 1, outPath: '${dir.path}/b.mp3');
    final effect = jsonDecode(fake.sent[0].body) as Map;
    expect(fake.sent[0].uri.path, '/v1/sound-generation');
    expect(effect, {'text': 'a whoosh', 'model_id': 'eleven_text_to_sound_v3', 'duration_seconds': 30.0});
    final music = jsonDecode(fake.sent[1].body) as Map;
    expect(fake.sent[1].uri.path, '/v1/music');
    expect(music['music_length_ms'], 3000);
    expect(music['model_id'], 'music_v2_5');
    expect(music['force_instrumental'], true);
  });

  test('voice clean-up uploads the file and keeps the format ElevenLabs sends', () async {
    final input = File('${dir.path}/voice.m4a')..writeAsBytesSync(List<int>.filled(1000, 1));
    final fake = FakeEleven((_) => audio('audio/wav'));
    final written = await client(fake).isolateVoice('k', inPath: input.path, outPath: '${dir.path}/clean.mp3');
    expect(written, '${dir.path}/clean.wav');
    expect(File(written).existsSync(), isTrue);
    expect(fake.sent.single.uri.path, '/v1/audio-isolation');
    expect(fake.sent.single.body, contains('name="audio"'));
  });

  test('voices come with readable descriptions', () async {
    final fake = FakeEleven(
      (_) => ResponseBody.fromString(
        jsonEncode({
          'voices': [
            {
              'voice_id': 'a1',
              'name': 'Aria',
              'labels': {'accent': 'american', 'gender': 'female', 'age': ''},
              'preview_url': 'https://example.com/a.mp3',
            },
            {'name': 'no id'},
          ],
          'has_more': false,
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      ),
    );
    final voices = await client(fake).voices('k');
    expect(voices.single.name, 'Aria');
    expect(voices.single.description, 'american · female');
    expect(fake.sent.single.uri.queryParameters['page_size'], '100');
  });

  group('errors say what to do', () {
    Future<AiException> failWith(int status, Map<String, dynamic> body) async {
      final fake = FakeEleven((_) => error(status, body));
      try {
        await client(fake).speak('k', voiceId: 'v', text: 't', outPath: '${dir.path}/x.mp3');
      } on AiException catch (e) {
        return e;
      }
      fail('no error');
    }

    test('a refused key points to Settings', () async {
      final e = await failWith(401, {
        'detail': {'code': 'invalid_api_key', 'message': 'Invalid API key'},
      });
      expect(e.needsKey, isTrue);
      expect(e.message, contains('Settings → AI services'));
    });

    test('no credits left', () async {
      final e = await failWith(402, {
        'detail': {'code': 'insufficient_credits', 'message': 'x'},
      });
      expect(e.message, contains('credits have run out'));
      expect(e.needsKey, isFalse);
    });

    test("ElevenLabs' own reason otherwise", () async {
      final e = await failWith(403, {
        'detail': {'code': 'feature_not_available', 'message': 'Music is not available on your current plan.'},
      });
      expect(e.message, 'ElevenLabs: Music is not available on your current plan.');
    });
  });

  test('keys show only their last characters', () {
    expect(keyTail('sk_1234567890abcd'), '••••abcd');
    expect(keyTail('ab'), '••••');
  });
}
