import 'package:flutter/foundation.dart';
import 'dart:io';
import 'dart:async';
import 'package:url_launcher/url_launcher.dart';

import 'package:dio/dio.dart';

import 'http_errors.dart';
import 'oauth.dart';
import 'social_client.dart';
import 'social_config.dart';
import 'social_models.dart';

/// YouTube uploads (Shorts and normal videos). Google's iOS OAuth clients use PKCE and no secret,
/// and redirect to the client id's reversed scheme.
class YouTubeClient extends SocialClient {
  YouTubeClient({
    required super.http,
    required super.webAuth,
    required super.server,
    this.pollEvery = const Duration(seconds: 5),
    this.waitAtMost = const Duration(minutes: 2),
  });

  final Duration pollEvery;
  final Duration waitAtMost;

  bool get _desktop => defaultTargetPlatform == TargetPlatform.macOS;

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
    final clientId = _desktop ? config.googleDesktopClientId : config.googleIosClientId;
    if (!(_desktop ? config.youtubeDesktop : config.youtube) || clientId == null) {
      throw SocialException('YouTube is not set up on your server yet. See docs/social-publishing.md.');
    }
    final scheme = reversedScheme(clientId);
    final listener = _desktop ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0) : null;
    final redirect = listener == null ? '$scheme:/oauth2redirect' : 'http://127.0.0.1:${listener.port}/oauth2redirect';
    final pkce = Pkce.generate();
    final state = newState('youtube');
    final authUrl = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': clientId,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': scopes.join(' '),
        'state': state,
        'code_challenge': pkce.challenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': _desktop ? 'consent select_account' : 'consent',
      });
    final Uri callback;
    try {
      if (listener == null) {
        callback = await webAuth.authenticate(authUrl, callbackScheme: scheme);
      } else {
        final answer = Completer<Uri>();
        listener.listen((request) async {
          if (request.uri.path != '/oauth2redirect' || request.uri.queryParameters['state'] != state) {
            request.response.statusCode = 400;
          } else {
            request.response.write('Return to Reaction Studio to finish connecting.');
            if (!answer.isCompleted) answer.complete(request.uri);
          }
          await request.response.close();
        });
        if (!await launchUrl(authUrl, mode: LaunchMode.externalApplication)) throw SocialException('Could not open your browser.');
        callback = await answer.future.timeout(const Duration(minutes: 3));
      }
    } finally { await listener?.close(force: true); }
    final code = codeFrom(callback, state);
    return platformCall('YouTube', () async {
      final Map<String, dynamic> token;
      if (_desktop) {
        token = await server.googleDesktopToken({'code': code, 'redirect_uri': redirect, 'code_verifier': pkce.verifier});
      } else {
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
      token = r.data!;
      }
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
          'desktop': _desktop,
          if (items.isNotEmpty) 'channelId': (items.first as Map)['id'],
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
    if (account.data['desktop'] == true) {
      final tokens = await server.googleDesktopToken({'refresh_token': refresh}, refresh: true);
      return account.copyWith(data: {...account.data, 'accessToken': tokens['access_token'], 'expiresAt': SocialClient.expiry(tokens['expires_in'])});
    }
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
    await request.checkpoint?.call('published', id);
    // A thumbnail is optional. Never retry a completed video because its cover failed.
    final thumbNote = request.coverPath?.isNotEmpty == true
        ? await applyThumbnail(account, id, request, reviewedBytes: request.coverBytes)
        : null;
    final notes = [if (request.youtubePrivacy != 'public') 'Uploaded as ${request.youtubePrivacy}.', ?thumbNote];
    return PublishOutcome(
      url: short ? 'https://youtube.com/shorts/$id' : 'https://youtu.be/$id',
      id: id,
      note: notes.isEmpty ? null : notes.join(' '),
      coverWarning: thumbNote,
    );
  });

  /// Applies a cover to an existing upload. A warning only concerns the cover,
  /// so retrying this operation must never submit the video again.
  Future<String?> applyThumbnail(
    SocialAccount account,
    String videoId,
    PublishRequest request, {
    Uint8List? reviewedBytes,
  }) async {
    final short = planFor(SocialPlatform.youtube, request.facts).kind == 'Short';
    final edit = short ? 'YouTube Studio → Content → Shorts' : 'YouTube Studio → Content → Videos';
    final cover = request.coverPath;
    if (cover == null || cover.isEmpty) return 'No cover file is available. Add a thumbnail in $edit.';
    try {
      final auth = {'Authorization': 'Bearer ${account.str('accessToken')}'};
      final length = reviewedBytes?.length ?? await File(cover).length();
      if (short) {
        final warning = await _waitForShort(videoId, auth);
        if (warning != null) return warning;
      }
      await http.post<dynamic>(
        'https://www.googleapis.com/upload/youtube/v3/thumbnails/set',
        queryParameters: {'videoId': videoId},
        data: reviewedBytes == null ? SocialClient.body(cover) : Stream.value(reviewedBytes),
        options: Options(
          headers: {...auth, Headers.contentLengthHeader: length},
          contentType: 'image/jpeg',
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      return null;
    } on FileSystemException {
      return 'Could not read the cover file. Add a thumbnail in $edit.';
    } on DioException catch (e) {
      final why = platformMessage(e.response?.data);
      // A 403 may apply to this video or be temporary, even for a verified channel.
      if (e.response?.statusCode == 403 && (why == null || why.toLowerCase().contains('permission'))) {
        return 'YouTube declined the custom thumbnail. Check channel feature eligibility or edit the thumbnail in $edit.';
      }
      if (e.response == null) return 'Could not confirm the thumbnail. Check it in $edit.';
      return 'Cover not set. ${why == null ? '' : '$why '}Edit the thumbnail in $edit.';
    } catch (_) {
      // Even an unexpected response cannot undo an already completed upload.
      return 'Could not confirm the thumbnail. Check it in $edit.';
    }
  }

  // YouTube can accept thumbnails.set during processing and then silently
  // replace the image. Wait for the owner-only processing status to succeed.
  Future<String?> _waitForShort(String videoId, Map<String, String> auth) async {
    const unavailable = 'Could not check YouTube processing. Retry the cover in a few minutes.';
    final elapsed = Stopwatch()..start();
    var failures = 0;
    do {
      try {
        final response = await http.get<Map<String, dynamic>>(
          'https://www.googleapis.com/youtube/v3/videos',
          queryParameters: {'part': 'processingDetails', 'id': videoId},
          options: Options(
            headers: auth,
            sendTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 10),
          ),
        );
        failures = 0;
        // Newly uploaded videos can be absent from videos.list briefly.
        if (response.data?['items'] case [{'processingDetails': {'processingStatus': String status}}, ...]) {
          switch (status) {
            case 'succeeded':
              return null;
            case 'failed':
            case 'terminated':
              return 'YouTube stopped processing this Short. Check the video in YouTube Studio.';
            case 'processing':
              break;
            default:
              return unavailable;
          }
        }
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        if (code == 401 || code == 403) {
          return 'Could not check processing. Reconnect the YouTube channel and retry the cover.';
        }
        final transient = code == 404 || (code != null && code >= 500) || connectionFailed(e);
        if (!transient || ++failures >= 3) return unavailable;
      }
      final remaining = waitAtMost - elapsed.elapsed;
      if (remaining <= pollEvery) break;
      await Future<void>.delayed(pollEvery);
    } while (elapsed.elapsed < waitAtMost);
    return 'YouTube is still processing this Short. Retry the cover in a few minutes.';
  }

  static String _title(PublishRequest request) {
    final source = request.title.trim().isNotEmpty ? request.title : request.caption.split('\n').first;
    final title = source.replaceAll(RegExp(r'[<>]'), '').trim();
    if (title.isEmpty) return 'Reaction';
    return title.length > 100 ? title.substring(0, 100) : title;
  }
}
