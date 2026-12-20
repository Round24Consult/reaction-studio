import 'package:dio/dio.dart';

import 'http_errors.dart';
import 'oauth.dart';
import 'social_client.dart';
import 'social_config.dart';
import 'social_models.dart';

/// Instagram Reels and Facebook Page videos through one Facebook login.
///
/// The Page's access token (it does not expire when made from a long-lived user token) posts to
/// the Page and to the Instagram professional account linked to it. The user token (about 60
/// days) is kept too: Meta's upload sessions for longer Facebook videos take only that one.
class MetaClient extends SocialClient {
  MetaClient({required super.http, required super.webAuth, required super.server, this.pollEvery, this.retryPause});

  static const graph = 'https://graph.facebook.com/v23.0';
  static const scopes = [
    'pages_show_list',
    'pages_read_engagement',
    'pages_manage_posts',
    'business_management',
    'instagram_basic',
    'instagram_content_publish',
    // For the dashboard: views, reach and audience, comments, and Facebook video numbers.
    'instagram_manage_insights',
    'instagram_manage_comments',
    'read_insights',
    'pages_read_user_content',
    'pages_manage_engagement',
  ];

  /// Shorter in tests.
  final Duration? pollEvery;

  /// The wait before the first retry of a refused upload; later retries wait longer. Shorter in tests.
  final Duration? retryPause;

  /// How many times a video is sent to Meta's upload host before giving up.
  static const uploadAttempts = 4;

  @override
  SocialService get service => SocialService.meta;

  @override
  Future<SocialAccount> connect(SocialConfig config, {ChoosePage? choosePage}) async {
    final appId = config.metaAppId;
    if (!config.meta || appId == null) {
      throw SocialException('Meta is not set up on your server yet. See docs/social-publishing.md.');
    }
    final state = newState('meta');
    final configId = config.metaConfigId;
    final callback = await webAuth.authenticate(
      Uri.https('www.facebook.com', '/v23.0/dialog/oauth', {
        'client_id': appId,
        'redirect_uri': config.redirectUri,
        'state': state,
        'response_type': 'code',
        // Facebook Login for Business takes the permissions from a saved configuration.
        if (configId != null) ...{'config_id': configId, 'override_default_response_type': 'true'}
        else 'scope': scopes.join(','),
      }),
      callbackScheme: SocialConfig.appScheme,
    );
    final code = codeFrom(callback, state);
    final token = await server.metaToken(code, config.redirectUri);
    final userToken = token['access_token'] as String;
    final pages = await platformCall('Facebook', () async {
      final r = await http.get<Map<String, dynamic>>(
        '$graph/me/accounts',
        queryParameters: {
          'fields': 'id,name,access_token,instagram_business_account{id,username}',
          'access_token': userToken,
        },
      );
      return [for (final p in r.data?['data'] as List? ?? const []) Map<String, dynamic>.from(p as Map)];
    });
    if (pages.isEmpty) {
      throw SocialException('No Facebook Page found. Create a Page, then connect again.');
    }
    var index = 0;
    if (pages.length > 1 && choosePage != null) {
      index = await choosePage([for (final p in pages) p['name'] as String? ?? 'Page']) ?? -1;
      if (index < 0) throw SocialException('No Page chosen.');
    }
    final page = pages[index];
    final ig = page['instagram_business_account'] as Map?;
    final igName = ig?['username'] as String?;
    return SocialAccount(
      service: service,
      name: [page['name'] as String? ?? 'Page', if (igName != null) '@$igName'].join(' · '),
      data: {
        'pageId': page['id'],
        'pageName': page['name'],
        'pageToken': page['access_token'],
        'userToken': userToken,
        'appId': appId,
        if (ig != null) 'igId': ig['id'],
        'igUsername': ?igName,
      },
    );
  }

  /// Adds the app id to logins made before it was kept: longer Facebook videos need it.
  @override
  Future<SocialAccount> fresh(SocialAccount account, SocialConfig config) async {
    final appId = config.metaAppId;
    if (appId == null || account.str('appId') == appId) return account;
    return account.copyWith(data: {...account.data, 'appId': appId});
  }

  @override
  Future<PublishOutcome> publish(
    SocialPlatform platform,
    SocialAccount account,
    PublishRequest request,
    void Function(double) onProgress,
  ) {
    final token = account.str('pageToken');
    if (token == null) throw SocialException('Connect Instagram & Facebook again in Settings.', needsReconnect: true);
    return platform == SocialPlatform.instagram
        ? _instagram(account, token, request, onProgress)
        : _facebook(account, token, request, onProgress);
  }

  Future<PublishOutcome> _instagram(
    SocialAccount account,
    String token,
    PublishRequest request,
    void Function(double) onProgress,
  ) => platformCall('Instagram', () async {
    final igId = account.str('igId');
    if (igId == null) {
      throw SocialException('Link an Instagram professional account to your Facebook Page, then connect again.');
    }
    // 1. A Reel container with a resumable upload.
    final container = await http.post<Map<String, dynamic>>(
      '$graph/$igId/media',
      queryParameters: {
        'media_type': 'REELS',
        'upload_type': 'resumable',
        'caption': request.caption,
        'share_to_feed': 'true',
        'thumb_offset': ?request.coverAtMs?.toString(),
        'access_token': token,
      },
    );
    final containerId = container.data!['id'] as String;
    final uploadUri = container.data!['uri'] as String? ?? 'https://rupload.facebook.com/ig-api-upload/v23.0/$containerId';
    // 2. The video bytes. Named, so a refused upload says it was the upload.
    await _upload('Instagram upload', uploadUri, token, request, onProgress);
    // 3. Instagram processes the video.
    await SocialClient.poll(
      () async {
        final r = await http.get<Map<String, dynamic>>(
          '$graph/$containerId',
          queryParameters: {'fields': 'status_code,status', 'access_token': token},
        );
        final status = r.data?['status_code'] as String?;
        if (status == 'ERROR' || status == 'EXPIRED') {
          throw SocialException('Instagram could not process the video (${r.data?['status'] ?? status}).');
        }
        return status == 'FINISHED' || status == 'PUBLISHED' ? status : null;
      },
      every: pollEvery ?? const Duration(seconds: 4),
      what: 'Instagram',
    );
    // 4. Publish it.
    final published = await platformCall(
      'Instagram publish',
      () => http.post<Map<String, dynamic>>(
        '$graph/$igId/media_publish',
        queryParameters: {'creation_id': containerId, 'access_token': token},
      ),
    );
    final mediaId = published.data!['id'] as String;
    final link = await http.get<Map<String, dynamic>>(
      '$graph/$mediaId',
      queryParameters: {'fields': 'permalink', 'access_token': token},
    );
    return PublishOutcome(url: link.data?['permalink'] as String?, id: mediaId);
  });

  Future<PublishOutcome> _facebook(
    SocialAccount account,
    String token,
    PublishRequest request,
    void Function(double) onProgress,
  ) => platformCall('Facebook', () async {
    final pageId = account.str('pageId')!;
    final plan = planFor(SocialPlatform.facebook, request.facts);
    if (plan.kind == 'Reel') {
      final start = await http.post<Map<String, dynamic>>(
        '$graph/$pageId/video_reels',
        queryParameters: {'upload_phase': 'start', 'access_token': token},
      );
      final videoId = start.data!['video_id'] as String;
      final uploadUrl = start.data!['upload_url'] as String? ?? 'https://rupload.facebook.com/video-upload/v23.0/$videoId';
      await _upload('Facebook upload', uploadUrl, token, request, onProgress);
      await http.post<Map<String, dynamic>>(
        '$graph/$pageId/video_reels',
        queryParameters: {
          'upload_phase': 'finish',
          'video_id': videoId,
          'video_state': 'PUBLISHED',
          'description': request.caption,
          'access_token': token,
        },
      );
      return PublishOutcome(url: 'https://www.facebook.com/reel/$videoId', id: videoId);
    }
    // Longer or wide: a Page video. Meta refuses a big file sent in one request (413), so the file
    // goes through a resumable upload session first and the video is made from it.
    final handle = await _uploadSession(account, request, onProgress);
    final r = await http.post<Map<String, dynamic>>(
      '$graph/$pageId/videos',
      data: {
        'access_token': token,
        'description': request.caption,
        if (request.title.trim().isNotEmpty) 'title': request.title.trim(),
        'fbuploader_video_file_chunk': handle,
      },
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );
    final videoId = '${r.data!['id']}';
    return PublishOutcome(url: 'https://www.facebook.com/$pageId/videos/$videoId', id: videoId);
  });

  /// Sends the video through Meta's resumable upload and returns the handle a Page video is made
  /// from. The session takes the user's login, not the Page's. When the connection drops or Meta
  /// has a passing fault, it asks Meta how much arrived and sends the rest.
  Future<String> _uploadSession(SocialAccount account, PublishRequest request, void Function(double) onProgress) async {
    final appId = account.str('appId');
    final userToken = account.str('userToken');
    if (appId == null || userToken == null) {
      throw SocialException(
        'Facebook: to post videos longer than 90 seconds, reconnect Instagram & Facebook in Settings.',
        needsReconnect: true,
      );
    }
    return platformCall('Facebook upload', () async {
      final bytes = request.facts.bytes;
      final session = await http.post<Map<String, dynamic>>(
        '$graph/$appId/uploads',
        queryParameters: {
          'file_name': 'video.mp4',
          'file_length': '$bytes',
          'file_type': 'video/mp4',
          'access_token': userToken,
        },
      );
      // "upload:<session>", sometimes with "?sig=..." after it: used as given.
      final url = '$graph/${session.data!['id']}';
      final auth = 'OAuth $userToken';
      for (var attempt = 1; ; attempt++) {
        try {
          final offset = attempt == 1 ? 0 : await _arrived(url, auth);
          final r = await http.post<Map<String, dynamic>>(
            url,
            data: SocialClient.body(request.path, offset),
            options: Options(
              headers: {
                'Authorization': auth,
                'file_offset': '$offset',
                Headers.contentLengthHeader: bytes - offset,
                Headers.contentTypeHeader: 'application/octet-stream',
              },
            ),
            onSendProgress: (sent, _) => onProgress(bytes > 0 ? (offset + sent) / bytes : 0),
          );
          final handle = r.data?['h'];
          if (handle is String && handle.isNotEmpty) return handle;
          throw SocialException('Facebook upload: Meta did not say where the video went. Try again.');
        } on DioException catch (e) {
          if (attempt == uploadAttempts || !failedForNow(e)) rethrow;
          await Future<void>.delayed((retryPause ?? const Duration(seconds: 3)) * attempt);
        }
      }
    });
  }

  /// How many bytes of an upload session Meta has, so an interrupted upload goes on from there.
  Future<int> _arrived(String url, String auth) async {
    final r = await http.get<Map<String, dynamic>>(url, options: Options(headers: {'Authorization': auth}));
    final offset = r.data?['file_offset'];
    return offset is int ? offset : int.tryParse('$offset') ?? 0;
  }

  /// Whether an upload failed for a passing reason: the connection broke, or Meta refused for now.
  static bool failedForNow(DioException e) => connectionFailed(e) || refusedForNow(e);

  /// Sends the video to Meta's upload host, trying again when the host refuses it for now.
  ///
  /// The host sometimes answers a good file with ProcessingFailedError ("Request processing
  /// failed", even when marked not retriable) and takes the same bytes into the same container a
  /// few seconds later; Meta's guide says to try the upload again.
  Future<void> _upload(
    String what,
    String url,
    String token,
    PublishRequest request,
    void Function(double) onProgress,
  ) async {
    final refused = await platformCall(what, () async {
      for (var attempt = 1; ; attempt++) {
        try {
          await _rupload(url, token, request, onProgress);
          return null;
        } on DioException catch (e) {
          if (!refusedForNow(e)) rethrow;
          if (attempt == uploadAttempts) return e;
          onProgress(0);
          await Future<void>.delayed((retryPause ?? const Duration(seconds: 3)) * attempt);
        }
      }
    });
    if (refused != null) {
      final reason = platformMessage(refused.response?.data) ?? failureDetail(refused);
      throw SocialException(
        "$what: Meta's server refused the video $uploadAttempts times ($reason). Try again in a few minutes.",
      );
    }
  }

  /// Whether the upload host refused for a passing reason, so the same upload may go through
  /// on another try: a ProcessingFailedError that isn't about the login, a timeout or a server fault.
  static bool refusedForNow(DioException e) {
    final status = e.response?.statusCode;
    if (status == null) return false;
    if (status == 408 || status >= 500) return true;
    final data = e.response?.data;
    final debug = data is Map ? data['debug_info'] : null;
    return status == 400 &&
        debug is Map &&
        debug['type'] == 'ProcessingFailedError' &&
        !'${debug['message']}'.toLowerCase().contains('unauthorized');
  }

  /// Meta's upload host: the whole file in one request, from offset 0.
  Future<void> _rupload(String url, String token, PublishRequest request, void Function(double) onProgress) async {
    await http.post<dynamic>(
      url,
      data: SocialClient.body(request.path),
      options: Options(
        headers: {
          'Authorization': 'OAuth $token',
          'offset': '0',
          'file_size': '${request.facts.bytes}',
          Headers.contentLengthHeader: request.facts.bytes,
          Headers.contentTypeHeader: 'application/octet-stream',
        },
      ),
      onSendProgress: (sent, total) => onProgress(request.facts.bytes > 0 ? sent / request.facts.bytes : 0),
    );
  }
}
