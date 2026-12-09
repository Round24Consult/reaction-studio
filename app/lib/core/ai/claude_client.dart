import 'dart:convert';

import 'package:dio/dio.dart';

import 'ai_errors.dart';

/// A post's text: title, caption and hashtags (without the #).
class PostDraft {
  const PostDraft({required this.title, required this.caption, required this.hashtags});

  final String title;
  final String caption;
  final List<String> hashtags;

  /// The caption with the hashtags after it, ready to post.
  String get captionWithTags {
    final tags = [
      for (final t in hashtags)
        if (t.replaceAll('#', '').trim().isNotEmpty) '#${t.replaceAll('#', '').replaceAll(' ', '')}',
    ];
    return [caption.trim(), if (tags.isNotEmpty) tags.join(' ')].where((s) => s.isNotEmpty).join('\n\n');
  }
}

/// The Claude API with your own key (Dart has no official Anthropic SDK, so plain HTTP).
class ClaudeClient {
  ClaudeClient(this.http, {this.base = 'https://api.anthropic.com'});

  final Dio http;
  final String base;

  static const model = 'claude-opus-5-5';
  static const apiVersion = '2026-10-21';

  /// Server-side fallback: a request the model declines is retried on Anthropic's recommended
  /// model for that kind of refusal, inside the same call.
  static const fallbackBeta = 'server-side-fallback-2026-07-01';

  Options _options(String key) => Options(
    headers: {'x-api-key': key, 'anthropic-version': apiVersion, 'content-type': 'application/json'},
  );

  /// Throws an [AiException] unless the API accepts [key]. Lists models, so it costs nothing.
  Future<void> checkKey(String key) => _call(() => http.get<dynamic>('$base/v1/models', options: _options(key)));

  static const _schema = {
    'type': 'object',
    'properties': {
      'title': {'type': 'string', 'description': 'A short, catchy title, at most 60 characters, no hashtags'},
      'caption': {
        'type': 'string',
        'description': "One or two sentences in the speaker's own voice that make people want to watch, no hashtags",
      },
      'hashtags': {
        'type': 'array',
        'items': {'type': 'string'},
        'description': 'Three to six relevant hashtags, each one word, without the # sign',
      },
    },
    'required': ['title', 'caption', 'hashtags'],
    'additionalProperties': false,
  };

  /// A title, caption and hashtags for a video called [videoTitle] in which the creator says
  /// [transcript].
  Future<PostDraft> writePost(String key, {required String transcript, required String videoTitle}) =>
      _call(() async {
        final options = _options(key);
        options.headers!['anthropic-beta'] = fallbackBeta;
        final r = await http.post<dynamic>(
          '$base/v1/messages',
          options: options,
          data: {
            'model': model,
            'max_tokens': 16000,
            'fallbacks': 'default',
            'system':
                'You write social media posts for short reaction videos. Match the creator\'s tone and '
                'language. Be specific to what they said; never invent facts. Keep it natural, not salesy.',
            'output_config': {
              'effort': 'low',
              'format': {'type': 'json_schema', 'schema': _schema},
            },
            'messages': [
              {
                'role': 'user',
                'content':
                    'The video is called "$videoTitle". This is what the creator says in it:\n\n'
                    '${transcript.trim().isEmpty ? '(nothing was said)' : transcript.trim()}\n\nWrite the post.',
              },
            ],
          },
        );
        final body = r.data is Map ? r.data as Map : const {};
        if (body['stop_reason'] == 'refusal') {
          throw AiException("Claude declined to write this post. Write the caption yourself, or try again.");
        }
        if (body['stop_reason'] == 'max_tokens') {
          throw AiException('Claude ran out of room writing the post. Try again.');
        }
        final text = [
          for (final block in body['content'] as List? ?? const [])
            if (block is Map && block['type'] == 'text') block['text'] as String? ?? '',
        ].join();
        try {
          final json = jsonDecode(text) as Map<String, dynamic>;
          return PostDraft(
            title: (json['title'] as String? ?? '').trim(),
            caption: (json['caption'] as String? ?? '').trim(),
            hashtags: [for (final t in json['hashtags'] as List? ?? const []) '$t'],
          );
        } on FormatException {
          throw AiException('Claude sent back something unexpected. Try again.');
        }
      });

  /// [texts] translated into [language] (its English name), one for one.
  Future<List<String>> translate(String key, {required List<String> texts, required String language}) =>
      _call(() async {
        final options = _options(key);
        options.headers!['anthropic-beta'] = fallbackBeta;
        final r = await http.post<dynamic>(
          '$base/v1/messages',
          options: options,
          data: {
            'model': model,
            'max_tokens': 16000,
            'fallbacks': 'default',
            'system':
                'You translate video captions. Keep each caption short and natural for on-screen text, '
                'keep names and slang sensible, and return exactly one translation per caption, in order.',
            'output_config': {
              'effort': 'low',
              'format': {
                'type': 'json_schema',
                'schema': {
                  'type': 'object',
                  'properties': {
                    'captions': {
                      'type': 'array',
                      'items': {'type': 'string'},
                    },
                  },
                  'required': ['captions'],
                  'additionalProperties': false,
                },
              },
            },
            'messages': [
              {
                'role': 'user',
                'content': 'Translate these ${texts.length} captions into $language:\n${jsonEncode(texts)}',
              },
            ],
          },
        );
        final body = r.data is Map ? r.data as Map : const {};
        if (body['stop_reason'] == 'refusal') throw AiException('Claude declined to translate these captions.');
        final text = [
          for (final block in body['content'] as List? ?? const [])
            if (block is Map && block['type'] == 'text') block['text'] as String? ?? '',
        ].join();
        try {
          final out = [for (final t in (jsonDecode(text) as Map)['captions'] as List) '$t'];
          if (out.length != texts.length) throw AiException('Claude returned a different number of captions. Try again.');
          return out;
        } on FormatException {
          throw AiException('Claude sent back something unexpected. Try again.');
        }
      });

  static Future<T> _call<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on DioException catch (e) {
      throw claudeError(e);
    }
  }
}

/// What went wrong with a Claude API request, in the app's words.
AiException claudeError(DioException e) {
  if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
    return AiException("Can't reach Claude. Check your connection.");
  }
  if (e.type == DioExceptionType.receiveTimeout) return AiException('Claude took too long to answer. Try again.');
  final data = e.response?.data;
  final error = data is Map ? data['error'] : null;
  final type = error is Map ? error['type'] as String? : null;
  final message = error is Map ? error['message'] as String? : null;
  final code = error is Map && error['details'] is Map ? (error['details'] as Map)['error_code'] as String? : null;
  switch (e.response?.statusCode) {
    case 401:
      return AiException("Claude didn't accept your API key. Check it in Settings → AI services.", needsKey: true);
    case 402:
      return AiException('Your Claude API account is out of credit. Add some in the Claude Console, then try again.');
    case 403:
      return AiException('Your Claude API key isn\'t allowed to do this${message == null ? '' : ': $message'}.');
    case 429:
      return AiException(
        code == 'enforced_spend_limit_reached'
            ? 'Your Claude API account reached its monthly spend limit.'
            : 'Claude is busy for your account right now. Try again in a moment.',
      );
    case 529:
      return AiException('Claude is overloaded right now. Try again in a moment.');
  }
  if (type == 'overloaded_error') return AiException('Claude is overloaded right now. Try again in a moment.');
  if (message != null && message.isNotEmpty) return AiException('Claude: $message');
  return AiException('Claude: the request failed${e.response?.statusCode == null ? '' : ' (${e.response!.statusCode})'}.');
}
