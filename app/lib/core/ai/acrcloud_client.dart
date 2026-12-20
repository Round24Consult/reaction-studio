import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import 'ai_errors.dart';

/// An ACRCloud project's host, access key and secret, stored together as one key.
class AcrCredentials {
  const AcrCredentials(this.host, this.accessKey, this.secret);

  final String host;
  final String accessKey;
  final String secret;

  /// How the three are kept in the Keychain.
  String get stored => '$host|$accessKey|$secret';

  static AcrCredentials? parse(String? stored) {
    final parts = stored?.split('|');
    if (parts == null || parts.length != 3 || parts.any((p) => p.trim().isEmpty)) return null;
    return AcrCredentials(
      parts[0].trim().replaceFirst(RegExp(r'^https?://'), '').replaceAll('/', ''),
      parts[1].trim(),
      parts[2].trim(),
    );
  }
}

/// A recognized song.
class MusicMatch {
  const MusicMatch({
    required this.title,
    required this.artists,
    this.album,
    this.label,
    required this.at,
    this.melody = false,
  });

  final String title;
  final String artists;
  final String? album;
  final String? label;
  final bool melody;

  /// Where in the video it was heard (seconds).
  final double at;
}

/// ACRCloud's music recognition with your own project: tells you which known songs a sound
/// sample contains.
class AcrCloudClient {
  AcrCloudClient(this.http);

  final Dio http;

  /// The base64 HMAC-SHA1 signature ACRCloud expects for a request at [timestamp].
  static String signature(AcrCredentials c, int timestamp) {
    final toSign = ['POST', '/v1/identify', c.accessKey, 'audio', '1', '$timestamp'].join('\n');
    return base64Encode(Hmac(sha1, utf8.encode(c.secret)).convert(utf8.encode(toSign)).bytes);
  }

  /// The song in [samplePath] (an audio file, best under 15 s), heard at [at] in the video, or
  /// null when it isn't known music.
  Future<MusicMatch?> identify(AcrCredentials c, String samplePath, {required double at, int? now}) async =>
      (await identifyAll(c, samplePath, at: at, now: now)).firstOrNull;

  Future<List<MusicMatch>> identifyAll(AcrCredentials c, String samplePath, {required double at, int? now}) async {
    final timestamp = now ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final bytes = await File(samplePath).length();
    try {
      final r = await http.post<dynamic>(
        'https://${c.host}/v1/identify',
        data: FormData.fromMap({
          'sample': await MultipartFile.fromFile(samplePath, filename: 'sample.m4a'),
          'access_key': c.accessKey,
          'data_type': 'audio',
          'signature_version': '1',
          'signature': signature(c, timestamp),
          'sample_bytes': '$bytes',
          'timestamp': '$timestamp',
        }),
      );
      var data = r.data;
      if (data is String) data = jsonDecode(data);
      final status = data is Map ? data['status'] as Map? : null;
      final code = (status?['code'] as num?)?.toInt();
      if (code == 1001) return const []; // No result: not known music.
      if (code != 0) {
        final msg = status?['msg'] as String? ?? 'error $code';
        if (code == 3001 || code == 3014) {
          throw AiException(
            "ACRCloud didn't accept your project's keys ($msg). Check them in Settings → AI services.",
            needsKey: true,
          );
        }
        if (code == 3003) throw AiException('Your ACRCloud project has used up its checks for now ($msg).');
        throw AiException('ACRCloud: $msg');
      }
      final metadata = (data as Map)['metadata'];
      if (metadata is! Map) throw AiException('ACRCloud sent back an incomplete result.');
      final matches = <MusicMatch>[];
      // Humming results are ranked alternatives. Show just the strongest
      // candidate per sample, distinct from exact recording results.
      for (final type in ['music', 'humming']) {
        final items = metadata[type];
        if (items is! List) continue;
        for (final m in items.whereType<Map>()) {
          final title = m['title'];
          if (title is! String || title.trim().isEmpty) continue;
          final artists = m['artists'];
          final album = m['album'];
          matches.add(
            MusicMatch(
              title: title,
              artists: artists is List
                  ? artists.whereType<Map>().map((a) => a['name']).whereType<String>().join(', ')
                  : '',
              album: album is Map ? album['name'] as String? : null,
              label: m['label'] as String?,
              at: at,
              melody: type == 'humming',
            ),
          );
          if (type == 'humming') break;
        }
      }
      return matches;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
        throw AiException("Can't reach ACRCloud. Check your connection and the host in Settings → AI services.");
      }
      throw AiException(
        'ACRCloud: the check failed${e.response?.statusCode == null ? '' : ' (${e.response!.statusCode})'}.',
      );
    }
  }
}

/// Cover short exports continuously and spread the same eight-request budget
/// across longer ones, including the ending. Times mark samples, not claims.
List<({double start, double length})> musicSamples(double duration) {
  if (!duration.isFinite || duration <= 0) return [];
  if (duration <= 10) return [(start: 0.0, length: duration)];
  final count = (duration / 10).ceil().clamp(2, 8);
  return [for (var i = 0; i < count; i++) (start: (duration - 10) * i / (count - 1), length: 10.0)];
}
