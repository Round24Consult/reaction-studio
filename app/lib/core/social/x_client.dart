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
          'userId': me.data?['data']?['id'],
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
    await request.checkpoint?.call('media', mediaId);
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
    // Link the preview to the processed video before posting. Only the video goes in media_ids.
    final cover = request.coverBytes;
    final warning = cover == null ? null : await _preview(auth, mediaId, cover);
    // 4. The post. Sent once only: if the connection drops after X made the post, sending it again
    // would post twice. The one exception is X refusing the text as too long: then no post was
    // made, and a shorter text is sent once.
    Future<Response<Map<String, dynamic>>> post(String text) => http.post<Map<String, dynamic>>(
      '$api/tweets',
      data: {
        'text': text,
        'media': {
          'media_ids': [mediaId],
        },
      },
      options: auth,
    );
    final text = postText(request.caption);
    Response<Map<String, dynamic>> tweet;
    try {
      tweet = await post(text);
    } on DioException catch (e) {
      final shorter = postText(request.caption, limit: shorterLimit);
      if (!tooLong(e) || shorter == text) rethrow;
      tweet = await post(shorter);
    }
    final postId = '${tweet.data!['data']['id']}';
    await request.checkpoint?.call('published', postId);
    return PublishOutcome(url: 'https://x.com/i/web/status/$postId', id: postId, note: warning, coverWarning: warning);
  });

  /// X accepts a JPEG upload followed by preview_image metadata on the video.
  /// Each request can consume API credits. Try once, then let the video post independently.
  Future<String?> _preview(Options auth, String videoId, List<int> cover) async {
    const warning = 'X did not confirm the custom cover. It may show a video frame.';
    const timeout = Duration(seconds: 30);
    final options = auth.copyWith(sendTimeout: timeout, receiveTimeout: timeout);
    try {
      final upload = await http.post<Map<String, dynamic>>(
        '$api/media/upload',
        data: FormData.fromMap({
          'media_category': 'tweet_image',
          'media': MultipartFile.fromBytes(cover, filename: 'cover.jpg', contentType: DioMediaType('image', 'jpeg')),
        }),
        options: options,
      );
      // X's metadata example uses a numeric media ID inside a structured media_key.
      final imageId = int.tryParse(_confirmedId(upload.data) ?? '', radix: 10);
      if (imageId == null || imageId <= 0) return warning;
      final response = await http.post<Map<String, dynamic>>(
        '$api/media/metadata',
        data: {
          'id': videoId,
          'metadata': {
            'preview_image': {
              'media_key': {'media': imageId, 'media_category': 'PreviewImage'},
            },
          },
        },
        options: options,
      );
      if (_confirmedId(response.data) != videoId) return warning;
      final applied = response.data?['data']?['associated_metadata'];
      if (applied != null && applied['preview_image']?['media_key']?['media']?.toString() != imageId.toString()) {
        return warning;
      }
      return null;
    } catch (_) {
      return warning;
    }
  }

  /// X can include errors alongside data in successful HTTP responses.
  static String? _confirmedId(Map<String, dynamic>? result) {
    final errors = result?['errors'];
    if (errors != null && (errors is! List || errors.isNotEmpty)) return null;
    final data = result?['data'];
    return data is Map ? data['id']?.toString() : null;
  }

  /// Whether X refused a post because its text is too long for the account.
  static bool tooLong(DioException e) {
    final status = e.response?.statusCode;
    final message = platformMessage(e.response?.data)?.toLowerCase() ?? '';
    return (status == 400 || status == 403) && message.contains('longer than') && message.contains('characters');
  }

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
    return connectionFailed(e);
  }

  /// The longest post, by X's count, for an account without Premium.
  static const maxLength = 280;

  /// The limit for the second try when X still finds the text too long.
  static const shorterLimit = 200;

  /// What a link counts as, whatever its length.
  static const linkLength = 23;

  /// [caption] as X post text: whole when it fits [limit] by X's count, otherwise cut after the
  /// last word that fits, with "…". A link is kept whole or left out, never cut in the middle.
  static String postText(String caption, {int limit = maxLength}) {
    final text = caption.trim();
    if (length(text) <= limit) return text;
    const more = '…';
    final room = limit - length(more);
    final kept = StringBuffer();
    var used = 0;
    for (final part in RegExp(r'\S+|\s+').allMatches(text)) {
      final weight = length(part[0]!);
      if (used + weight > room) break;
      kept.write(part[0]);
      used += weight;
    }
    var cut = kept.toString();
    if (cut.trim().isEmpty) {
      // The first word alone is too long: cut it by characters.
      final chars = StringBuffer();
      for (final rune in text.runes) {
        final next = '$chars${String.fromCharCode(rune)}';
        if (length(next) > room) break;
        chars.write(String.fromCharCode(rune));
      }
      cut = chars.toString();
    }
    return '${cut.replaceFirst(RegExp(r'[\s,;:.!?\-–—]+$'), '')}$more';
  }

  /// How long X counts [text] (its twitter-text rules): a link is 23 whatever its length; letters
  /// and punctuation of Latin, Greek, Cyrillic, Hebrew, Arabic and other alphabets up to U+10FF,
  /// and general punctuation such as ’ and —, are 1; everything else, including emoji, CJK, • and
  /// …, is 2. An emoji made of several code points (skin tone, family, flag) counts 2 once.
  /// Where this can't be sure it counts high, so a text it passes is never too long for X.
  static int length(String text) {
    var total = 0;
    var from = 0;
    for (final link in _link.allMatches(text)) {
      total += _textLength(text.substring(from, link.start)) + linkLength;
      from = link.end;
    }
    return total + _textLength(text.substring(from));
  }

  /// A web address, with or without http(s)://. Words such as "Node.js" are counted as links too,
  /// which only counts high.
  static final _link = RegExp(
    r'(?:https?://)?(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?![a-z0-9-])(?::\d+)?'
    r'''(?:[/?#]\S*[^\s.,!?;:)\]'"…])?''',
    caseSensitive: false,
  );

  static bool _light(int c) =>
      c <= 0x10FF || (c >= 0x2000 && c <= 0x200D) || (c >= 0x2010 && c <= 0x201F) || (c >= 0x2032 && c <= 0x2037);

  static int _textLength(String text) {
    var total = 0;
    int? previous;
    var joined = false;
    var flagOpen = false;
    for (final c in text.runes) {
      final afterEmoji = previous != null && !_light(previous);
      int weight;
      if (joined) {
        // The part after a zero-width joiner belongs to the emoji before it.
        weight = 0;
        joined = false;
      } else if (c == 0x200D && afterEmoji) {
        weight = 0;
        joined = true;
      } else if ((c == 0xFE0F || c == 0xFE0E) && afterEmoji) {
        weight = 0; // emoji or text style of the emoji before it
      } else if (c == 0x20E3 && (previous == 0xFE0F || previous == 0xFE0E)) {
        weight = 0; // keycap: 1️⃣ counts 2 from its first two parts
      } else if (c >= 0x1F3FB && c <= 0x1F3FF && afterEmoji) {
        weight = 0; // skin tone
      } else if (c >= 0xE0020 && c <= 0xE007F && afterEmoji) {
        weight = 0; // the tags of a flag such as England's
      } else if (c >= 0x1F1E6 && c <= 0x1F1FF && flagOpen) {
        weight = 0; // the second letter of a country flag
      } else {
        weight = _light(c) ? 1 : 2;
      }
      flagOpen = c >= 0x1F1E6 && c <= 0x1F1FF && !flagOpen;
      total += weight;
      previous = c;
    }
    return total;
  }
}
