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
  TikTokClient({required super.http, required super.webAuth, required super.server, this.pollEvery, this.waitAtMost});

  static const api = 'https://open.tiktokapis.com/v2';
  // TikTok can reject the entire login on its own page before redirecting back to the app.
  static const scopes = ['user.info.basic', 'video.upload'];
  static const dashboardScopes = ['user.info.stats', 'video.list'];

  /// One piece when the file is up to 64 MB; otherwise 10 MB pieces, the last one taking the rest
  /// (TikTok accepts 5-64 MB pieces and a last piece of up to 128 MB).
  static const singleLimit = 64 * 1024 * 1024;
  static const pieceSize = 10 * 1024 * 1024;

  /// The pause between questions about where the video is. Shorter in tests.
  final Duration? pollEvery;

  /// How long to wait for TikTok to put the video in the inbox. Shorter in tests.
  final Duration? waitAtMost;

  static const inInbox = 'In your TikTok inbox. Open TikTok to finish posting.';

  @override
  SocialService get service => SocialService.tiktok;

  @override
  Future<SocialAccount> connect(SocialConfig config, {ChoosePage? choosePage, bool includeStats = false}) async {
    final key = config.tiktokClientKey;
    if (!config.tiktok || key == null) {
      throw SocialException('TikTok is not set up on your server yet. See docs/social-publishing.md.');
    }
    final requested = [...scopes, if (includeStats) ...dashboardScopes].join(',');
    final state = newState('tiktok');
    final callback = await webAuth.authenticate(
      Uri.https('www.tiktok.com', '/v2/auth/authorize/', {
        'client_key': key,
        'scope': requested,
        'response_type': 'code',
        'redirect_uri': config.redirectUri,
        'state': state,
      }),
      callbackScheme: SocialConfig.appScheme,
    );
    if (callback.queryParameters['error'] == 'invalid_scope') {
      throw SocialException(
        includeStats
            ? 'TikTok rejected a permission. Turn off TikTok analytics and connect again.'
            : 'TikTok rejected the login permissions. Check user.info.basic and video.upload in TikTok for Developers.',
      );
    }
    final code = codeFrom(callback, state);
    final token = await server.tiktokToken(code, config.redirectUri);
    final granted = token['scope'] as String? ?? callback.queryParameters['scopes'] ?? requested;
    _requirePosting(granted);
    final name = await platformCall('TikTok', () async {
      final r = await http.get<Map<String, dynamic>>(
        '$api/user/info/',
        queryParameters: {'fields': 'open_id,display_name'},
        options: Options(headers: {'Authorization': 'Bearer ${token['access_token']}'}),
      );
      return r.data?['data']?['user']?['display_name'] as String?;
    });
    return SocialAccount(
      service: service,
      name: name ?? 'TikTok account',
      data: {..._tokens(token), 'scope': granted},
    );
  }

  static void _requirePosting(String? scope) {
    if (scope == null) return; // Older connections predate stored grants.
    final granted = scope.split(RegExp(r'[,\s]+')).toSet();
    if (!granted.containsAll(scopes)) {
      throw SocialException(
        'Reconnect TikTok and allow basic profile access and video uploads to send drafts.',
        needsReconnect: true,
      );
    }
  }

  Map<String, dynamic> _tokens(Map<String, dynamic> token) => {
    'accessToken': token['access_token'],
    'refreshToken': ?token['refresh_token'],
    'openId': ?token['open_id'],
    'scope': ?token['scope'],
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
    _requirePosting(account.str('scope'));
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
    if (init.data?['data']?['publish_id'] is String) await request.checkpoint?.call('tiktok-upload', init.data!['data']['publish_id'] as String);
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
    final publishId = init.data!['data']['publish_id'] as String?;
    if (publishId == null) return const PublishOutcome(confirmed: false, note: 'Sent to TikTok. Check your TikTok inbox.');
    return _arrival(publishId, auth);
  });

  /// Asks TikTok until the video is in the inbox or TikTok refuses it. TikTok checks and processes
  /// the video first, which takes a few seconds to a minute.
  Future<PublishOutcome> _arrival(String publishId, Map<String, String> auth) async {
    final end = DateTime.now().add(waitAtMost ?? const Duration(minutes: 3));
    while (true) {
      final Map<String, dynamic>? reply;
      try {
        final r = await http.post<Map<String, dynamic>>(
          '$api/post/publish/status/fetch/',
          data: {'publish_id': publishId},
          options: Options(headers: auth, contentType: 'application/json; charset=UTF-8'),
        );
        reply = r.data;
      } on DioException catch (e) {
        // The video is uploaded and only the question failed, so the post hasn't failed.
        return _unconfirmed(platformMessage(e.response?.data) ?? failureDetail(e));
      }
      final error = reply?['error'] as Map?;
      if (error != null && error['code'] != 'ok') return _unconfirmed('${error['message'] ?? error['code']}');
      final data = reply?['data'] as Map?;
      switch (data?['status']) {
        case 'SEND_TO_USER_INBOX':
          return PublishOutcome(id: publishId, draft: true, note: inInbox);
        case 'PUBLISH_COMPLETE':
          return PublishOutcome(id: publishId, note: 'Posted on TikTok.');
        case 'FAILED':
          throw refused(data?['fail_reason'] as String?);
      }
      if (DateTime.now().isAfter(end)) {
        return const PublishOutcome(
          confirmed: false,
          note: 'Uploaded. TikTok is still processing it, then it goes to your TikTok inbox. Open TikTok to finish posting.',
        );
      }
      await Future<void>.delayed(pollEvery ?? const Duration(seconds: 3));
    }
  }

  static PublishOutcome _unconfirmed(String why) => PublishOutcome(
    confirmed: false,
    note: "Uploaded, but TikTok didn't say whether it reached your inbox ($why). Check your TikTok inbox.",
  );

  /// TikTok's reason for refusing a video, in words.
  static SocialException refused(String? reason) {
    if (reason == 'auth_removed') {
      return SocialException('TikTok: this app no longer has access. Connect TikTok again.', needsReconnect: true);
    }
    return SocialException("TikTok didn't take the video (${(reason ?? 'no reason given').replaceAll('_', ' ')}).");
  }
}
