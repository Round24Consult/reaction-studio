import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'ai_errors.dart';

/// One of HeyGen's avatar looks.
class AvatarLook {
  const AvatarLook({required this.id, required this.name, this.previewImage, this.mine = false});

  /// Passed as avatar_id when making a video.
  final String id;
  final String name;
  final String? previewImage;

  /// Your own avatar (a digital twin or photo avatar) rather than a preset.
  final bool mine;
}

/// HeyGen with your own key: an avatar that says your script, as a video.
class HeyGenClient {
  HeyGenClient(this.http, {this.base = 'https://api.heygen.com', this.pollEvery = const Duration(seconds: 5)});

  final Dio http;
  final String base;
  final Duration pollEvery;

  Options _auth(String key) => Options(headers: {'x-api-key': key}, contentType: Headers.jsonContentType);

  /// Throws an [AiException] unless HeyGen accepts [key].
  Future<void> checkKey(String key) => _call(() => http.get<dynamic>('$base/v3/users/me', options: _auth(key)));

  /// Your own avatars first, then HeyGen's presets.
  Future<List<AvatarLook>> looks(String key) => _call(() async {
    Future<List<AvatarLook>> page(String ownership) async {
      final r = await http.get<dynamic>(
        '$base/v3/avatars/looks',
        queryParameters: {'ownership': ownership, 'limit': 50},
        options: _auth(key),
      );
      final data = r.data is Map ? (r.data as Map)['data'] : null;
      return [
        for (final l in data is List ? data : const [])
          if (l is Map && l['id'] is String)
            AvatarLook(
              id: l['id'] as String,
              name: l['name'] as String? ?? 'Avatar',
              previewImage: l['preview_image_url'] as String?,
              mine: ownership == 'private',
            ),
      ];
    }

    return [...await page('private'), ...await page('public')];
  });

  /// The shape HeyGen offers nearest to [aspect] (width / height).
  static String aspectRatio(double aspect) {
    const options = {'16:9': 16 / 9, '9:16': 9 / 16, '4:5': 4 / 5, '5:4': 5 / 4, '1:1': 1.0};
    return options.entries.reduce((a, b) => (a.value - aspect).abs() <= (b.value - aspect).abs() ? a : b).key;
  }

  /// [avatarId] saying [script] in its own voice, saved to [outPath] (MP4). Waits until HeyGen
  /// has made it, which can take several minutes.
  Future<void> avatarVideo(
    String key, {
    required String avatarId,
    required String script,
    required double aspect,
    required String outPath,
    Duration timeout = const Duration(minutes: 20),
  }) => _call(() async {
    final created = await http.post<dynamic>(
      '$base/v3/videos',
      data: {
        'type': 'avatar',
        'avatar_id': avatarId,
        'script': script,
        'aspect_ratio': aspectRatio(aspect),
        'resolution': '1080p',
        'title': 'Reaction Studio',
      },
      options: _auth(key),
    );
    final body = created.data is Map ? (created.data as Map)['data'] : null;
    final id = body is Map ? body['video_id'] as String? : null;
    if (id == null) throw AiException("HeyGen didn't start the video. Try again.");
    final end = DateTime.now().add(timeout);
    while (true) {
      final r = await http.get<dynamic>('$base/v3/videos/$id', options: _auth(key));
      final data = r.data is Map ? (r.data as Map)['data'] as Map? : null;
      switch (data?['status']) {
        case 'completed':
          final url = data?['video_url'] as String?;
          if (url == null) throw AiException('HeyGen made the video but sent no link. Try again.');
          await File(outPath).parent.create(recursive: true);
          await http.download(url, outPath);
          return;
        case 'failed':
          final why = data?['failure_message'] ?? data?['failure_code'] ?? 'unknown reason';
          throw AiException("HeyGen couldn't make the video: $why.");
      }
      if (DateTime.now().isAfter(end)) throw AiException('HeyGen is taking too long. The video may still appear in your HeyGen account.');
      await Future<void>.delayed(pollEvery);
    }
  });

  static Future<T> _call<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on DioException catch (e) {
      throw heyGenError(e);
    }
  }
}

/// What went wrong with a HeyGen request, in the app's words.
AiException heyGenError(DioException e) {
  if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
    return AiException("Can't reach HeyGen. Check your connection.");
  }
  final status = e.response?.statusCode;
  final data = e.response?.data;
  final error = data is Map ? data['error'] : null;
  final message = error is Map ? error['message'] as String? : (data is Map ? data['message'] as String? : null);
  final code = error is Map ? error['code'] as String? : null;
  if (status == 401) {
    return AiException("HeyGen didn't accept your API key. Check it in Settings → AI services.", needsKey: true);
  }
  if (status == 402 || (code?.contains('credit') ?? false) || (code?.contains('quota') ?? false)) {
    return AiException('Your HeyGen credits have run out. Add more on heygen.com, then try again.');
  }
  if (status == 429) return AiException('HeyGen is busy for your account right now. Try again in a moment.');
  if (message != null && message.isNotEmpty) return AiException('HeyGen: $message');
  return AiException('HeyGen: the request failed${status == null ? '' : ' ($status)'}.');
}
