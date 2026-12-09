import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import 'ai_errors.dart';

/// A voice you can pick for generated speech.
class ElevenVoice {
  const ElevenVoice({required this.id, required this.name, this.description = '', this.previewUrl});

  final String id;
  final String name;

  /// Accent, age, gender and use, as ElevenLabs labels them.
  final String description;
  final String? previewUrl;
}

/// ElevenLabs, with your own API key: speech, sound effects and music from a description, and
/// your voice with the background noise taken out. Each call returns audio saved to a file.
class ElevenLabsClient {
  ElevenLabsClient(this.http, {this.base = 'https://api.elevenlabs.io'});

  final Dio http;
  final String base;

  static const speechModel = 'eleven_multilingual_v2';
  static const soundModel = 'eleven_text_to_sound_v3';
  static const musicModel = 'music_v2_5';
  static const _format = {'output_format': 'mp3_44100_128'};

  Options _auth(String key, {ResponseType type = ResponseType.json}) =>
      Options(headers: {'xi-api-key': key}, responseType: type);

  /// Throws an [AiException] unless ElevenLabs accepts [key].
  Future<void> checkKey(String key) => _call(() => http.get<dynamic>('$base/v1/models', options: _auth(key)));

  /// The voices you can use, ElevenLabs' own first.
  Future<List<ElevenVoice>> voices(String key) => _call(() async {
    final r = await http.get<dynamic>(
      '$base/v2/voices',
      queryParameters: {'page_size': 100, 'include_total_count': false},
      options: _auth(key),
    );
    final data = r.data is Map ? r.data as Map : const {};
    return [
      for (final v in data['voices'] as List? ?? const [])
        if (v is Map && v['voice_id'] is String)
          ElevenVoice(
            id: v['voice_id'] as String,
            name: v['name'] as String? ?? 'Voice',
            description: [
              for (final k in const ['accent', 'age', 'gender', 'use_case', 'descriptive'])
                if ((v['labels'] as Map?)?[k] case final String label when label.isNotEmpty) label,
            ].join(' · '),
            previewUrl: v['preview_url'] as String?,
          ),
    ];
  });

  /// Reads [text] aloud with [voiceId] into [outPath] (MP3).
  Future<void> speak(String key, {required String voiceId, required String text, required String outPath}) =>
      _audio(
        outPath,
        () => http.post<List<int>>(
          '$base/v1/text-to-speech/$voiceId',
          queryParameters: _format,
          data: {'text': text, 'model_id': speechModel},
          options: _auth(key, type: ResponseType.bytes),
        ),
      );

  /// A sound effect from a description into [outPath] (MP3). [seconds]: 0.5–30, or null to let
  /// ElevenLabs choose.
  Future<void> soundEffect(String key, {required String prompt, double? seconds, required String outPath}) =>
      _audio(
        outPath,
        () => http.post<List<int>>(
          '$base/v1/sound-generation',
          queryParameters: _format,
          data: {
            'text': prompt,
            'model_id': soundModel,
            if (seconds != null) 'duration_seconds': seconds.clamp(0.5, 30.0),
          },
          options: _auth(key, type: ResponseType.bytes),
        ),
      );

  /// Instrumental music from a description into [outPath] (MP3), [seconds] long (3–300).
  Future<void> music(String key, {required String prompt, required double seconds, required String outPath}) =>
      _audio(
        outPath,
        () => http.post<List<int>>(
          '$base/v1/music',
          queryParameters: _format,
          data: {
            'prompt': prompt,
            'music_length_ms': (seconds.clamp(3.0, 300.0) * 1000).round(),
            'model_id': musicModel,
            'force_instrumental': true,
          },
          options: _auth(key, type: ResponseType.bytes),
        ),
      );

  /// Your voice from [inPath] with the background noise taken out, into [outPath]. Returns the
  /// path written, whose extension follows the format ElevenLabs sent.
  Future<String> isolateVoice(String key, {required String inPath, required String outPath}) => _call(() async {
    final r = await http.post<List<int>>(
      '$base/v1/audio-isolation',
      data: FormData.fromMap({'audio': await MultipartFile.fromFile(inPath, filename: 'voice.m4a')}),
      options: _auth(key, type: ResponseType.bytes),
    );
    final type = r.headers.value(Headers.contentTypeHeader) ?? '';
    final ext = type.contains('wav')
        ? '.wav'
        : type.contains('mp4') || type.contains('m4a') || type.contains('aac')
        ? '.m4a'
        : '.mp3';
    final out = outPath.replaceFirst(RegExp(r'\.[^./]+$'), '') + ext;
    await _write(out, r.data);
    return out;
  });

  Future<void> _audio(String outPath, Future<Response<List<int>>> Function() request) => _call(() async {
    final r = await request();
    await _write(outPath, r.data);
  });

  static Future<void> _write(String path, List<int>? bytes) async {
    if (bytes == null || bytes.length < 256) {
      throw AiException('ElevenLabs sent back no sound. Try again.');
    }
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  }

  /// Runs a request, turning ElevenLabs' errors into a readable [AiException].
  static Future<T> _call<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on DioException catch (e) {
      throw elevenLabsError(e);
    }
  }
}

/// What went wrong with an ElevenLabs request, in the app's words.
AiException elevenLabsError(DioException e) {
  if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
    return AiException("Can't reach ElevenLabs. Check your connection.");
  }
  if (e.type == DioExceptionType.receiveTimeout) {
    return AiException('ElevenLabs took too long to answer. Try again.');
  }
  final status = e.response?.statusCode;
  var data = e.response?.data;
  if (data is List<int>) {
    try {
      data = jsonDecode(utf8.decode(data));
    } on FormatException {
      data = null;
    }
  }
  final detail = data is Map ? data['detail'] : null;
  final message = detail is Map
      ? detail['message'] as String?
      : detail is String
      ? detail
      : null;
  final code = detail is Map ? (detail['code'] ?? detail['status']) as String? : null;
  switch (status) {
    case 401:
      return AiException(
        "ElevenLabs didn't accept your API key. Check it in Settings → AI services.",
        needsKey: true,
      );
    case 402:
      return AiException('Your ElevenLabs credits have run out. Add more on elevenlabs.io, then try again.');
    case 429:
      return AiException('ElevenLabs is busy right now. Try again in a moment.');
  }
  if (code == 'quota_exceeded' || code == 'insufficient_credits') {
    return AiException('Your ElevenLabs credits have run out. Add more on elevenlabs.io, then try again.');
  }
  if (message != null && message.isNotEmpty) return AiException('ElevenLabs: $message');
  return AiException('ElevenLabs: the request failed${status == null ? '' : ' ($status)'}.');
}
