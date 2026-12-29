import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'http_errors.dart';
import 'oauth.dart';
import 'social_client.dart';
import 'social_config.dart';
import 'social_models.dart';

/// A fresh upload is safe before sending the video or after a terminal processing failure.
class InstagramContainerFailure extends SocialException {
  InstagramContainerFailure(String status)
    : super(
        status == 'EXPIRED'
            ? 'The Instagram upload expired. Retry to send the video again.'
            : 'Instagram could not process this Reel. Check the video before retrying.',
      );

  InstagramContainerFailure.cover({bool reconnect = false})
    : super(
        reconnect
            ? 'Reconnect Instagram in Settings.'
            : 'Instagram could not prepare the Reel with its cover. Check the cover and try again.',
        needsReconnect: reconnect,
      );
}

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
        if (configId != null) ...{
          'config_id': configId,
          'override_default_response_type': 'true',
        } else
          'scope': scopes.join(','),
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
    final coverUrl = request.coverUrl;
    final params = {
      'media_type': 'REELS',
      'upload_type': 'resumable',
      'caption': request.caption,
      'share_to_feed': 'true',
      if (coverUrl != null) 'cover_url': coverUrl else 'thumb_offset': ?request.coverAtMs?.toString(),
      'access_token': token,
    };
    final Response<Map<String, dynamic>> container;
    try {
      // Keep temporary cover links out of request URLs and persisted diagnostics.
      container = await http.post<Map<String, dynamic>>(
        '$graph/$igId/media',
        queryParameters: coverUrl == null ? params : null,
        data: coverUrl == null ? null : params,
        options: coverUrl == null ? null : Options(contentType: Headers.formUrlEncodedContentType),
      );
    } on DioException catch (e) {
      if (coverUrl == null) rethrow;
      // A Graph error can echo the submitted URL. No video has been sent yet.
      throw InstagramContainerFailure.cover(reconnect: _pageAccessDenied(e));
    }
    final containerId = container.data?['id'];
    if (containerId is! String || containerId.isEmpty) {
      if (coverUrl != null) throw InstagramContainerFailure.cover();
      throw SocialException('Instagram did not provide a Reel upload ID.');
    }
    await request.checkpoint?.call('container', containerId);
    final uploadUri =
        container.data!['uri'] as String? ?? 'https://rupload.facebook.com/ig-api-upload/v23.0/$containerId';
    await _upload('Instagram upload', uploadUri, token, request, onProgress, instagram: true);
    onProgress(1);
    return finishInstagram(account, containerId, request, waitForProcessing: true);
  });

  /// A GET never submits the Reel. A finished container still needs media_publish.
  Future<String> instagramStatus(SocialAccount account, String containerId) => platformCall('Instagram', () async {
    final token = account.str('pageToken');
    if (token == null) throw SocialException('Reconnect Instagram in Settings.', needsReconnect: true);
    final r = await http.get<Map<String, dynamic>>(
      '$graph/$containerId',
      queryParameters: {'fields': 'status_code', 'access_token': token},
    );
    final status = r.data?['status_code'];
    if (status == 'ERROR' || status == 'EXPIRED') throw InstagramContainerFailure(status as String);
    if (status == 'FINISHED' || status == 'PUBLISHED' || status == 'IN_PROGRESS') return status as String;
    throw SocialException('Instagram did not return a recognizable status. Check again in Publishing history.');
  });

  /// Recheck the original container immediately before publishing, including after a restart.
  /// Never re-send the video or blindly retry a publish whose response was lost.
  Future<PublishOutcome> finishInstagram(
    SocialAccount account,
    String containerId,
    PublishRequest request, {
    bool waitForProcessing = false,
  }) => platformCall('Instagram', () async {
    final token = account.str('pageToken');
    final igId = account.str('igId');
    if (token == null || igId == null) throw SocialException('Reconnect Instagram in Settings.', needsReconnect: true);

    Future<PublishOutcome> alreadyPublished() async {
      // A container ID is not a media ID and cannot be used for insights or a permalink.
      await request.checkpoint?.call('container-published', containerId);
      return const PublishOutcome(note: 'Instagram confirmed publication.');
    }

    var status = await instagramStatus(account, containerId);
    for (var i = 0; waitForProcessing && status == 'IN_PROGRESS' && i < 5; i++) {
      await Future<void>.delayed(pollEvery ?? const Duration(minutes: 1));
      status = await instagramStatus(account, containerId);
    }
    if (status == 'PUBLISHED') return alreadyPublished();
    if (status != 'FINISHED') {
      return const PublishOutcome(
        confirmed: false,
        note: 'Instagram is still processing. Check status again in a minute.',
      );
    }

    final Response<Map<String, dynamic>> published;
    try {
      published = await http.post<Map<String, dynamic>>(
        '$graph/$igId/media_publish',
        queryParameters: {'creation_id': containerId, 'access_token': token},
      );
    } on DioException {
      if (await instagramStatus(account, containerId) == 'PUBLISHED') return alreadyPublished();
      rethrow;
    }
    final mediaId = published.data?['id'];
    if (mediaId is! String || mediaId.isEmpty) {
      if (await instagramStatus(account, containerId) == 'PUBLISHED') return alreadyPublished();
      throw SocialException('Instagram did not confirm publication. Check status again before retrying.');
    }
    await request.checkpoint?.call('published', mediaId);
    try {
      final link = await http.get<Map<String, dynamic>>(
        '$graph/$mediaId',
        queryParameters: {'fields': 'permalink', 'access_token': token},
      );
      return PublishOutcome(url: link.data?['permalink'] as String?, id: mediaId);
    } on DioException {
      return PublishOutcome(id: mediaId, note: 'Published. The link is temporarily unavailable.');
    }
  });

  Future<PublishOutcome> _facebook(
    SocialAccount account,
    String token,
    PublishRequest request,
    void Function(double) onProgress,
  ) => platformCall('Facebook', () async {
    final pageId = account.str('pageId')!;
    Future<PublishOutcome> published(String videoId, String url) async {
      // Save the video ID before any optional work. A cover retry never needs the video.
      await request.checkpoint?.call('published', videoId);
      final bytes = request.coverBytes;
      final warning = bytes == null ? null : await applyFacebookCover(account, videoId, bytes);
      return PublishOutcome(url: url, id: videoId, note: warning, coverWarning: warning);
    }

    final plan = planFor(SocialPlatform.facebook, request.facts);
    if (plan.kind == 'Reel') {
      final start = await http.post<Map<String, dynamic>>(
        '$graph/$pageId/video_reels',
        queryParameters: {'upload_phase': 'start', 'access_token': token},
      );
      final videoId = start.data!['video_id'] as String;
      final uploadUrl =
          start.data!['upload_url'] as String? ?? 'https://rupload.facebook.com/video-upload/v23.0/$videoId';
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
      return published(videoId, 'https://www.facebook.com/reel/$videoId');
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
    return published(videoId, 'https://www.facebook.com/$pageId/videos/$videoId');
  });

  /// Sets the preferred thumbnail on an existing Page video, including Page Reels.
  /// A warning only concerns the cover. The video has already been submitted.
  Future<String?> applyFacebookCover(SocialAccount account, String videoId, Uint8List bytes) async {
    const reconnect = 'Reconnect Facebook in Settings and check Page permissions before retrying the cover.';
    const unconfirmed = 'Facebook did not confirm the cover. Check the video on your Page before retrying the cover.';
    final token = account.str('pageToken');
    if (token == null) return reconnect;
    final auth = {'Authorization': 'Bearer $token'};
    final url = '$graph/${Uri.encodeComponent(videoId)}';
    try {
      // Facebook extracts its own thumbnails during processing. Wait for that to finish.
      for (var attempt = 0; ; attempt++) {
        final status = await http.get<Map<String, dynamic>>(
          url,
          queryParameters: {'fields': 'status'},
          options: Options(headers: auth, receiveTimeout: const Duration(seconds: 10)),
        );
        final state = status.data?['status']?['video_status'];
        if (state == 'ready') break;
        if (state == 'error') return 'Facebook could not process the video. Check the video on your Page.';
        if (state != 'processing' && state != 'uploading') return unconfirmed;
        if (attempt == 8) return 'Facebook is still processing the video. Retry the cover in a few minutes.';
        await Future<void>.delayed(pollEvery ?? const Duration(seconds: 5));
      }
      final result = await http.post<Map<String, dynamic>>(
        '$url/thumbnails',
        data: FormData.fromMap({
          'is_preferred': 'true',
          'source': MultipartFile.fromBytes(bytes, filename: 'cover.jpg', contentType: DioMediaType('image', 'jpeg')),
        }),
        options: Options(
          headers: auth,
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      return result.data?['success'] == true ? null : unconfirmed;
    } on DioException catch (e) {
      return _pageAccessDenied(e) ? reconnect : unconfirmed;
    } catch (_) {
      // Do not expose raw Graph responses or turn a confirmed post into a retry.
      return unconfirmed;
    }
  }

  static bool _pageAccessDenied(DioException e) {
    if (e.response?.statusCode == 401 || e.response?.statusCode == 403) return true;
    if (e.response?.data case {'error': {'code': 10 || 190 || 200 || 283}}) return true;
    return false;
  }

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
    void Function(double) onProgress, {
    bool instagram = false,
  }) async {
    final refused = await platformCall(what, () async {
      for (var attempt = 1; ; attempt++) {
        try {
          await _rupload(url, token, request, onProgress);
          return null;
        } on DioException catch (e) {
          // The host may reject a second write because the first one already arrived.
          // Its debug_info.message can itself be a JSON string. Only Graph can confirm
          // whether it is safe to proceed, including after a lost upload response.
          if (instagram && _checkContainerInstead(e)) return null;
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

  static bool _checkContainerInstead(DioException e) {
    if (connectionFailed(e)) return true;
    final code = e.response?.statusCode;
    if (code == 408 || (code != null && code >= 500)) return true;
    final message = (platformMessage(e.response?.data) ?? '').toLowerCase();
    return message.contains('container is not in the status to upload') ||
        message.contains('container is not in a state to upload');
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
    final response = await http.post<dynamic>(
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
    final body = response.data;
    if (body is Map && (body['success'] == false || body['error'] != null)) {
      throw DioException.badResponse(
        statusCode: response.statusCode ?? 200,
        requestOptions: response.requestOptions,
        response: response,
      );
    }
  }
}
