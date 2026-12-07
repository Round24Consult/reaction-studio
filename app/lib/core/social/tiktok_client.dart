import 'dart:math';

import 'package:dio/dio.dart';

import 'http_errors.dart';
import 'oauth.dart';
import 'social_client.dart';
import 'social_config.dart';
import 'social_models.dart';

/// Sends videos to TikTok. Until TikTok audits the app, apps may only post privately, so the
/// video goes to your TikTok inbox as a draft: open TikTok, add sounds or text, and post.
class TikTokClient extends SocialClient {
  TikTokClient({required super.http, required super.webAuth, required super.server});

  static const api = 'https://open.tiktokapis.com/v2';
  static const scopes = ['user.info.basic', 'video.upload'];

  /// One piece when the file is up to 64 MB; otherwise 10 MB pieces, the last one taking the rest
  /// (TikTok accepts 5-64 MB pieces and a last piece of up to 128 MB).
  static const singleLimit = 64 * 1024 * 1024;
  static const pieceSize = 10 * 1024 * 1024;

  @override
  SocialService get service => SocialService.tiktok;

  @override
  Future<SocialAccount> connect(SocialConfig config, {ChoosePage? choosePage}) async {
    final key = config.tiktokClientKey;
    if (!config.tiktok || key == null) {
      throw SocialException('TikTok is not set up on your server yet. See docs/social-publishing.md.');
    }
    final state = newState('tiktok');
    final callback = await webAuth.authenticate(
      Uri.https('www.tiktok.com', '/v2/auth/authorize/', {
        'client_key': key,
        'scope': scopes.join(','),
        'response_type': 'code',
        'redirect_uri': config.redirectUri,
        'state': state,
      }),
      callbackScheme: SocialConfig.appScheme,
    );
    final code = codeFrom(callback, state);
    final token = await server.tiktokToken(code, config.redirectUri);
    final name = await platformCall('TikTok', () async {
      final r = await http.get<Map<String, dynamic>>(
        '$api/user/info/',
        queryParameters: {'fields': 'open_id,display_name'},
        options: Options(headers: {'Authorization': 'Bearer ${token['access_token']}'}),
      );
      return r.data?['data']?['user']?['display_name'] as String?;
    });
    return SocialAccount(service: service, name: name ?? 'TikTok account', data: _tokens(token));
  }

  Map<String, dynamic> _tokens(Map<String, dynamic> token) => {
    'accessToken': token['access_token'],
    'refreshToken': token['refresh_token'],
    'openId': token['open_id'],
    'expiresAt': SocialClient.expiry(token['expires_in']),
  };

  @override
  Future<SocialAccount> fresh(SocialAccount account, SocialConfig config) async {
    if (!account.needsRefresh) return account;
    final refresh = account.str('refreshToken');
    if (refresh == null) throw SocialException('Connect TikTok again in Settings.', needsReconnect: true);
    final token = await server.tiktokRefresh(refresh);
    return account.copyWith(data: {...account.data, ..._tokens(token)});
  }

  /// (pieceSize, pieceCount) for a file of [bytes].
  static (int, int) pieces(int bytes) {
    if (bytes <= singleLimit) return (bytes, 1);
    return (pieceSize, bytes ~/ pieceSize);
  }

  @override
  Future<PublishOutcome> publish(
    SocialPlatform platform,
    SocialAccount account,
    PublishRequest request,
    void Function(double) onProgress,
  ) => platformCall('TikTok', () async {
    final auth = {'Authorization': 'Bearer ${account.str('accessToken')}'};
    final bytes = request.facts.bytes;
    final (size, count) = pieces(bytes);
    final init = await http.post<Map<String, dynamic>>(
      '$api/post/publish/inbox/video/init/',
      data: {
        'source_info': {
          'source': 'FILE_UPLOAD',
          'video_size': bytes,
          'chunk_size': size,
          'total_chunk_count': count,
        },
      },
      options: Options(headers: auth, contentType: 'application/json; charset=UTF-8'),
    );
    final error = init.data?['error'] as Map?;
    if (error != null && error['code'] != 'ok') {
      throw SocialException('TikTok: ${error['message'] ?? error['code']}');
    }
    final uploadUrl = init.data!['data']['upload_url'] as String;
    for (var i = 0; i < count; i++) {
      final start = i * size;
      final end = i == count - 1 ? bytes : min(start + size, bytes);
      await http.put<dynamic>(
        uploadUrl,
        data: SocialClient.body(request.path, start, end),
        options: Options(
          headers: {
            Headers.contentLengthHeader: end - start,
            'Content-Range': 'bytes $start-${end - 1}/$bytes',
          },
          contentType: 'video/mp4',
        ),
        onSendProgress: (sent, _) => onProgress((start + sent) / bytes),
      );
    }
    return const PublishOutcome(note: 'Sent to your TikTok inbox. Open TikTok to finish posting.');
  });
}
