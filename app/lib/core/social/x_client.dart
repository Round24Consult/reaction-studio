import 'dart:math';

import 'package:dio/dio.dart';

import 'http_errors.dart';
import 'oauth.dart';
import 'social_client.dart';
import 'social_config.dart';
import 'social_models.dart';

/// Posts with a video on X. The X app is a public (native) client: OAuth 2.0 with PKCE and no
/// secret. X's API is pay-per-use: each post and upload uses credits from your developer account.
class XClient extends SocialClient {
  XClient({required super.http, required super.webAuth, required super.server, this.pollEvery, this.retryPause});

  static const api = 'https://api.x.com/2';
  static const scopes = ['tweet.read', 'tweet.write', 'users.read', 'media.write', 'offline.access'];
  static const chunk = 4 * 1024 * 1024;
  final Duration? pollEvery;

  /// The wait before the first new try of an upload step; later tries wait longer. Shorter in tests.
  final Duration? retryPause;

  /// How many times each upload step is sent before giving up.
  static const attempts = 4;

  @override
  SocialService get service => SocialService.x;

  @override
  Future<SocialAccount> connect(SocialConfig config, {ChoosePage? choosePage}) async {
    final clientId = config.xClientId;
    if (!config.x || clientId == null) {
      throw SocialException('X is not set up on your server yet. See docs/social-publishing.md.');
    }
    final pkce = Pkce.generate();
    final state = newState('x');
    final callback = await webAuth.authenticate(
      Uri.https('x.com', '/i/oauth2/authorize', {
        'response_type': 'code',
        'client_id': clientId,
        'redirect_uri': config.redirectUri,
        'scope': scopes.join(' '),
        'state': state,
        'code_challenge': pkce.challenge,
        'code_challenge_method': 'S256',
      }),
      callbackScheme: SocialConfig.appScheme,
    );
    final code = codeFrom(callback, state);
    return platformCall('X', () async {
      final r = await http.post<Map<String, dynamic>>(
        '$api/oauth2/token',
        data: {
          'code': code,
          'grant_type': 'authorization_code',
          'client_id': clientId,
          'redirect_uri': config.redirectUri,
          'code_verifier': pkce.verifier,
        },
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final token = r.data!;
      final me = await http.get<Map<String, dynamic>>(
        '$api/users/me',
        options: Options(headers: {'Authorization': 'Bearer ${token['access_token']}'}),
      );
      final username = me.data?['data']?['username'] as String?;
      return SocialAccount(
        service: service,
        name: username == null ? 'X account' : '@$username',
        data: {
          'clientId': clientId,
          'accessToken': token['access_token'],
          'refreshToken': token['refresh_token'],
          'expiresAt': SocialClient.expiry(token['expires_in']),
        },
      );
    });
  }

  @override
  Future<SocialAccount> fresh(SocialAccount account, SocialConfig config) async {
    if (!account.needsRefresh) return account;
    final refresh = account.str('refreshToken');
    if (refresh == null) throw SocialException('Connect X again in Settings.', needsReconnect: true);
    return platformCall('X', () async {
      final r = await http.post<Map<String, dynamic>>(
        '$api/oauth2/token',
        data: {'grant_type': 'refresh_token', 'refresh_token': refresh, 'client_id': account.str('clientId')},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      return account.copyWith(
        data: {
          ...account.data,
          'accessToken': r.data!['access_token'],
          // X rotates refresh tokens.
          'refreshToken': r.data!['refresh_token'] ?? refresh,
          'expiresAt': SocialClient.expiry(r.data!['expires_in']),
        },
      );
    });
  }

  @override
  Future<PublishOutcome> publish(
    SocialPlatform platform,
    SocialAccount account,
    PublishRequest request,
    void Function(double) onProgress,
  ) => platformCall('X', () async {
    final auth = Options(headers: {'Authorization': 'Bearer ${account.str('accessToken')}'});
    final bytes = request.facts.bytes;
    // 1. Start a chunked media upload.
    final init = await _again(
      () => http.post<Map<String, dynamic>>(
        '$api/media/upload/initialize',
        data: {'media_type': 'video/mp4', 'total_bytes': bytes, 'media_category': 'tweet_video'},
        options: auth,
      ),
    );
    final mediaId = init.data!['data']['id'] as String;
    // 2. Send it in pieces. X keeps a piece by its index, so a piece whose connection dropped is
    // sent again.
    var segment = 0;
    for (var start = 0; start < bytes; start += chunk) {
      final end = min(start + chunk, bytes);
      final index = segment;
      await _again(
        () => http.post<dynamic>(
          '$api/media/upload/$mediaId/append',
          // A new form each try: a form's body can only be sent once.
          data: FormData.fromMap({
            'segment_index': index,
            'media': MultipartFile.fromStream(
              () => SocialClient.body(request.path, start, end),
              end - start,
              filename: 'video.mp4',
            ),
          }),
          options: auth,
        ),
      );
      segment++;
      onProgress(end / bytes);
    }
    // 3. Finish and wait for X to process the video.
    final finalize = await _again(
      () => http.post<Map<String, dynamic>>('$api/media/upload/$mediaId/finalize', options: auth),
    );
    var processing = finalize.data?['data']?['processing_info'] as Map?;
    if (processing != null && processing['state'] != 'succeeded') {
      await SocialClient.poll(
        () async {
          final r = await _again(
            () => http.get<Map<String, dynamic>>(
              '$api/media/upload',
              queryParameters: {'command': 'STATUS', 'media_id': mediaId},
              options: auth,
            ),
          );
          processing = r.data?['data']?['processing_info'] as Map?;
          final state = processing?['state'];
          if (state == 'failed') {
            throw SocialException('X could not process the video: ${processing?['error']?['message'] ?? 'failed'}.');
          }
          return state == 'succeeded' || processing == null ? 'done' : null;
        },
        every: pollEvery ?? const Duration(seconds: 3),
        what: 'X',
      );
    }
    // 4. The post. Sent once only: if the connection drops after X made the post, sending it again
    // would post twice.
    final tweet = await http.post<Map<String, dynamic>>(
      '$api/tweets',
      data: {
        'text': postText(request.caption),
        'media': {
          'media_ids': [mediaId],
        },
      },
      options: auth,
    );
    final postId = '${tweet.data!['data']['id']}';
    return PublishOutcome(url: 'https://x.com/i/web/status/$postId', id: postId);
  });

  /// Sends one upload step, again when the connection drops or X has a passing fault.
  Future<T> _again<T>(Future<T> Function() send) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await send();
      } on DioException catch (e) {
        if (attempt == attempts || !failedForNow(e)) rethrow;
        await Future<void>.delayed((retryPause ?? const Duration(seconds: 2)) * attempt);
      }
    }
  }

  /// Whether a request failed for a passing reason, so the same request may go through on another
  /// try: the connection dropped or timed out, or X answered with a timeout or a server fault.
  static bool failedForNow(DioException e) {
    final status = e.response?.statusCode;
    if (status != null) return status == 408 || status >= 500;
    return switch (e.type) {
      DioExceptionType.connectionError ||
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => true,
      _ => droppedReason(e) != null,
    };
  }

  /// X's limit for accounts without Premium is 280 characters.
  static String postText(String caption) {
    final text = caption.trim();
    return text.length > 280 ? '${text.substring(0, 279)}…' : text;
  }
}
