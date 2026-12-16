import 'dart:io';

import 'package:dio/dio.dart';

import 'http_errors.dart';
import 'oauth.dart';
import 'social_client.dart';
import 'social_config.dart';
import 'social_models.dart';

/// YouTube uploads (Shorts and normal videos). Google's iOS OAuth clients use PKCE and no secret,
/// and redirect to the client id's reversed scheme.
class YouTubeClient extends SocialClient {
  YouTubeClient({required super.http, required super.webAuth, required super.server});

  static const scopes = [
    'https://www.googleapis.com/auth/youtube.upload',
    'https://www.googleapis.com/auth/youtube.readonly',
    // For the dashboard: watch time and audience.
    'https://www.googleapis.com/auth/yt-analytics.readonly',
  ];
  static const tokenUrl = 'https://oauth2.googleapis.com/token';

  @override
  SocialService get service => SocialService.youtube;

  /// "123-abc.apps.googleusercontent.com" -> "com.googleusercontent.apps.123-abc".
  static String reversedScheme(String clientId) =>
      'com.googleusercontent.apps.${clientId.replaceAll('.apps.googleusercontent.com', '')}';

  @override
  Future<SocialAccount> connect(SocialConfig config, {ChoosePage? choosePage}) async {
    final clientId = config.googleIosClientId;
    if (!config.youtube || clientId == null) {
      throw SocialException('YouTube is not set up on your server yet. See docs/social-publishing.md.');
    }
    final scheme = reversedScheme(clientId);
    final redirect = '$scheme:/oauth2redirect';
    final pkce = Pkce.generate();
    final state = newState('youtube');
    final callback = await webAuth.authenticate(
      Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': clientId,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': scopes.join(' '),
        'state': state,
        'code_challenge': pkce.challenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': 'consent',
      }),
      callbackScheme: scheme,
    );
    final code = codeFrom(callback, state);
    return platformCall('YouTube', () async {
      final r = await http.post<Map<String, dynamic>>(
        tokenUrl,
        data: {
          'client_id': clientId,
          'code': code,
          'code_verifier': pkce.verifier,
          'grant_type': 'authorization_code',
          'redirect_uri': redirect,
        },
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final token = r.data!;
      final access = token['access_token'] as String;
      final channel = await http.get<Map<String, dynamic>>(
        'https://www.googleapis.com/youtube/v3/channels',
        queryParameters: {'part': 'snippet', 'mine': 'true'},
        options: Options(headers: {'Authorization': 'Bearer $access'}),
      );
      final items = channel.data?['items'] as List? ?? const [];
      final title = items.isEmpty ? null : (items.first as Map)['snippet']?['title'] as String?;
      return SocialAccount(
        service: service,
        name: title ?? 'YouTube channel',
        data: {
          'clientId': clientId,
          'accessToken': access,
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
    if (refresh == null) throw SocialException('Connect YouTube again in Settings.', needsReconnect: true);
    return platformCall('YouTube', () async {
      final r = await http.post<Map<String, dynamic>>(
        tokenUrl,
        data: {'client_id': account.str('clientId'), 'grant_type': 'refresh_token', 'refresh_token': refresh},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      return account.copyWith(
        data: {
          ...account.data,
          'accessToken': r.data!['access_token'],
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
  ) => platformCall('YouTube', () async {
    final auth = {'Authorization': 'Bearer ${account.str('accessToken')}'};
    final short = planFor(SocialPlatform.youtube, request.facts).kind == 'Short';
    final title = _title(request);
    // 1. A resumable upload session with the video's details.
    final session = await http.post<dynamic>(
      'https://www.googleapis.com/upload/youtube/v3/videos',
      queryParameters: {'uploadType': 'resumable', 'part': 'snippet,status'},
      data: {
        'snippet': {'title': title, 'description': request.caption, 'categoryId': '22'},
        'status': {'privacyStatus': request.youtubePrivacy, 'selfDeclaredMadeForKids': false},
      },
      options: Options(
        headers: {
          ...auth,
          'X-Upload-Content-Length': '${request.facts.bytes}',
          'X-Upload-Content-Type': 'video/mp4',
        },
        contentType: 'application/json; charset=UTF-8',
      ),
    );
    final location = session.headers.value('location');
    if (location == null) throw SocialException('YouTube did not start the upload.');
    // 2. The video bytes.
    final r = await http.put<Map<String, dynamic>>(
      location,
      data: SocialClient.body(request.path),
      options: Options(
        headers: {...auth, Headers.contentLengthHeader: request.facts.bytes},
        contentType: 'video/mp4',
      ),
      onSendProgress: (sent, _) => onProgress(request.facts.bytes > 0 ? sent / request.facts.bytes : 0),
    );
    final id = r.data!['id'] as String;
    // 3. The cover as a custom thumbnail. YouTube allows it only on verified channels, so a
    // refusal is noted rather than failing the post.
    String? thumbNote;
    final cover = request.coverPath;
    if (cover != null && File(cover).existsSync()) {
      try {
        final length = File(cover).lengthSync();
        await http.post<dynamic>(
          'https://www.googleapis.com/upload/youtube/v3/thumbnails/set',
          queryParameters: {'videoId': id},
          data: SocialClient.body(cover),
          options: Options(headers: {...auth, Headers.contentLengthHeader: length}, contentType: 'image/jpeg'),
        );
      } on DioException catch (e) {
        final why = platformMessage(e.response?.data);
        thumbNote = "Cover not set${why == null ? '' : ': $why'} (custom thumbnails need a verified YouTube channel).";
      }
    }
    final notes = [if (request.youtubePrivacy != 'public') 'Uploaded as ${request.youtubePrivacy}.', ?thumbNote];
    return PublishOutcome(
      url: short ? 'https://youtube.com/shorts/$id' : 'https://youtu.be/$id',
      id: id,
      note: notes.isEmpty ? null : notes.join(' '),
    );
  });

  static String _title(PublishRequest request) {
    final source = request.title.trim().isNotEmpty ? request.title : request.caption.split('\n').first;
    final title = source.replaceAll(RegExp(r'[<>]'), '').trim();
    if (title.isEmpty) return 'Reaction';
    return title.length > 100 ? title.substring(0, 100) : title;
  }
}
