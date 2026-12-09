import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/ai/ai_errors.dart';
import 'package:reaction_studio/core/ai/claude_client.dart';

class Sent {
  Sent(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, dynamic> headers;
  final String body;
}

class FakeClaude implements HttpClientAdapter {
  FakeClaude(this.reply);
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
    sent.add(Sent(o.method, o.uri, o.headers, utf8.decode(bytes)));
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

Map<String, dynamic> message(String text, {String stop = 'end_turn'}) => {
  'id': 'msg_1',
  'type': 'message',
  'role': 'assistant',
  'model': 'claude-opus-5-5',
  'stop_reason': stop,
  'content': [
    {'type': 'thinking', 'thinking': '', 'signature': 'x'},
    {'type': 'text', 'text': text},
  ],
};

void main() {
  ClaudeClient client(FakeClaude fake) => ClaudeClient(Dio()..httpClientAdapter = fake);

  test('writes a post: headers, model, JSON output and the refusal fallback', () async {
    final fake = FakeClaude(
      (_) => json(
        200,
        message(jsonEncode({'title': 'This zoom is wild', 'caption': 'I did not expect that.', 'hashtags': ['tech', '#phones']})),
      ),
    );
    final draft = await client(fake).writePost('sk-ant-test', transcript: 'look at the zoom', videoTitle: 'New phone');
    expect(draft.title, 'This zoom is wild');
    expect(draft.captionWithTags, 'I did not expect that.\n\n#tech #phones');
    final s = fake.sent.single;
    expect(s.uri.toString(), 'https://api.anthropic.com/v1/messages');
    expect(s.headers['x-api-key'], 'sk-ant-test');
    expect(s.headers['anthropic-version'], '2026-10-21');
    expect(s.headers['anthropic-beta'], 'server-side-fallback-2026-07-01');
    final body = jsonDecode(s.body) as Map<String, dynamic>;
    expect(body['model'], 'claude-opus-5-5');
    expect(body['fallbacks'], 'default');
    expect(body['output_config']['effort'], 'low');
    expect(body['output_config']['format']['type'], 'json_schema');
    expect(body['output_config']['format']['schema']['additionalProperties'], false);
    expect(body.containsKey('thinking'), isFalse, reason: 'Opus 5.5 rejects disabling thinking');
    expect(body.containsKey('temperature'), isFalse, reason: 'sampling settings are rejected on 2026-10-21');
    expect((body['messages'] as List).single['content'], contains('look at the zoom'));
  });

  test('a refusal says so instead of reading the content', () async {
    final fake = FakeClaude((_) => json(200, message('', stop: 'refusal')));
    await expectLater(
      client(fake).writePost('k', transcript: 't', videoTitle: 'v'),
      throwsA(isA<AiException>().having((e) => e.message, 'message', contains('declined'))),
    );
  });

  test('checking a key lists models, which costs nothing', () async {
    final fake = FakeClaude((_) => json(200, {'data': [], 'has_more': false}));
    await client(fake).checkKey('k');
    expect(fake.sent.single.method, 'GET');
    expect(fake.sent.single.uri.path, '/v1/models');
  });

  group('errors say what to do', () {
    Future<AiException> failWith(int status, Map<String, dynamic> error) async {
      final fake = FakeClaude((_) => json(status, {'type': 'error', 'error': error}));
      try {
        await client(fake).writePost('k', transcript: 't', videoTitle: 'v');
      } on AiException catch (e) {
        return e;
      }
      fail('no error');
    }

    test('a refused key points to Settings', () async {
      final e = await failWith(401, {'type': 'authentication_error', 'message': 'invalid x-api-key'});
      expect(e.needsKey, isTrue);
      expect(e.message, contains('Settings → AI services'));
    });

    test('the monthly spend limit is not called a rate limit', () async {
      final e = await failWith(429, {
        'type': 'rate_limit_error',
        'message': 'x',
        'details': {'error_code': 'enforced_spend_limit_reached'},
      });
      expect(e.message, contains('monthly spend limit'));
    });

    test('overloaded and other errors', () async {
      expect((await failWith(529, {'type': 'overloaded_error', 'message': 'Overloaded'})).message, contains('overloaded'));
      expect(
        (await failWith(400, {'type': 'invalid_request_error', 'message': 'bad thing'})).message,
        'Claude: bad thing',
      );
    });
  });
}
