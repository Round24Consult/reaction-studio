import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/services/download_api.dart';
import 'package:reaction_studio/core/social/http_errors.dart';
import 'package:reaction_studio/core/social/meta_client.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_config.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/social/tiktok_client.dart';
import 'package:reaction_studio/core/social/x_client.dart';
import 'package:reaction_studio/core/social/youtube_client.dart';

/// A request the app sent.
class Sent {
  Sent(this.method, this.uri, this.headers, this.bytes);
  final String method;
  final Uri uri;
  final Map<String, dynamic> headers;
  final int bytes;
  @override
  String toString() => '$method ${uri.host}${uri.path}';
}

typedef Reply = ResponseBody Function(RequestOptions o);

/// Answers platform requests from a table of (method, url part) -> reply.
class FakePlatforms implements HttpClientAdapter {
  FakePlatforms(this.routes);
  final List<(String, String, Reply)> routes;
  final List<Sent> sent = [];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    var bytes = 0;
    if (body != null) {
      await for (final chunk in body) {
        bytes += chunk.length;
      }
    }
    sent.add(Sent(o.method, o.uri, o.headers, bytes));
    for (final (method, part, reply) in routes) {
      if (o.method == method && o.uri.toString().contains(part)) return reply(o);
    }
    return json(404, {
      'error': {'message': 'no route for ${o.method} ${o.uri}'},
    });
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody json(int status, Object body, {Map<String, List<String>> headers = const {}}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
    ...headers,
  },
);

/// Completes logins at once, echoing the state back with a code.
class FakeWebAuth extends WebAuth {
  Uri? opened;
  String? scheme;
  @override
  Future<Uri> authenticate(Uri url, {required String callbackScheme}) async {
    opened = url;
    scheme = callbackScheme;
    return Uri.parse('$callbackScheme://oauth?code=the-code&state=${url.queryParameters['state']}');
  }
}

const config = SocialConfig(
  redirectUri: 'https://rv24.example.com/oauth/callback',
  metaAppId: '111',
  xClientId: 'x-id',
  googleIosClientId: '123-abc.apps.googleusercontent.com',
  tiktokClientKey: 'tk',
  meta: true,
  youtube: true,
  x: true,
  tiktok: true,
);

DownloadApi fakeServer(List<String> calls) {
  final dio = Dio()
    ..httpClientAdapter = FakePlatforms([
      (
        'POST',
        '/v1/social/meta/token',
        (o) {
          calls.add('meta ${o.data}');
          return json(200, {'access_token': 'long-user', 'expires_in': 5184000});
        },
      ),
      (
        'POST',
        '/v1/social/tiktok/token',
        (o) => json(200, {'access_token': 'tt', 'refresh_token': 'tr', 'open_id': 'oid', 'expires_in': 86400}),
      ),
      ('POST', '/v1/social/tiktok/refresh', (o) => json(200, {'access_token': 'tt2', 'refresh_token': 'tr2', 'expires_in': 86400})),
      ('GET', '/v1/social/config', (o) => json(200, {'redirect_uri': config.redirectUri, 'meta': true, 'meta_app_id': '111'})),
    ]);
  return DownloadApi(baseUrl: 'https://rv24.example.com', token: 't', dio: dio);
}

Future<(String, int)> videoFile(int bytes) async {
  final dir = await Directory.systemTemp.createTemp('social');
  final file = File('${dir.path}/v.mp4');
  await file.writeAsBytes(Uint8List(bytes));
  return (file.path, bytes);
}

const vertical = VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: 0);

void main() {
  test('PKCE challenge is the unpadded base64url SHA-256 of the verifier', () {
    // Reference value computed separately with Python's hashlib and base64.urlsafe_b64encode.
    expect(
      Pkce.challengeFor('dBjftJeZ4CVP-mJ92K9mmLpjOGe7bL2DWlj9xjdSJaY'),
      '85jPvYEXSpV_klmXFPZT47g3LVtwLbKO6TnQx9vnrn4',
    );
    final pkce = Pkce.generate();
    expect(pkce.verifier.length, greaterThanOrEqualTo(43));
    expect(pkce.verifier.contains('='), isFalse);
  });

  test('a login answer must carry the same state and a code', () {
    expect(codeFrom(Uri.parse('rv24://oauth?code=c&state=s'), 's'), 'c');
    expect(() => codeFrom(Uri.parse('rv24://oauth?code=c&state=other'), 's'), throwsA(isA<SocialException>()));
    expect(
      () => codeFrom(Uri.parse('rv24://oauth?error=access_denied&error_description=Denied&state=s'), 's'),
      throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('Denied'))),
    );
  });

  group('platform rules', () {
    VideoFacts v(int w, int h, double d) => VideoFacts(width: w, height: h, durationSec: d, bytes: 1);

    test('vertical clips are Reels and Shorts, wide ones are videos', () {
      expect(planFor(SocialPlatform.facebook, v(1080, 1920, 45)).kind, 'Reel');
      expect(planFor(SocialPlatform.facebook, v(1080, 1920, 120)).kind, 'Video');
      expect(planFor(SocialPlatform.facebook, v(1920, 1080, 45)).kind, 'Video');
      expect(planFor(SocialPlatform.youtube, v(1080, 1920, 170)).kind, 'Short');
      expect(planFor(SocialPlatform.youtube, v(1080, 1080, 180)).kind, 'Short');
      expect(planFor(SocialPlatform.youtube, v(1080, 1920, 200)).kind, 'Video');
      expect(planFor(SocialPlatform.instagram, v(1920, 1080, 60)).ok, isTrue);
    });

    test('lengths a platform refuses are explained', () {
      expect(planFor(SocialPlatform.x, v(1080, 1920, 150)).problem, contains('2 min 20 s'));
      expect(planFor(SocialPlatform.tiktok, v(1080, 1920, 2)).problem, contains('3 s to 10 min'));
      expect(planFor(SocialPlatform.instagram, v(1080, 1920, 16 * 60)).ok, isFalse);
    });
  });

  test('Meta login picks the Page, keeps its token and the linked Instagram', () async {
    final platforms = FakePlatforms([
      (
        'GET',
        '/me/accounts',
        (o) => json(200, {
          'data': [
            {
              'id': 'p1',
              'name': 'My Page',
              'access_token': 'page-token',
              'instagram_business_account': {'id': 'ig1', 'username': 'me'},
            },
          ],
        }),
      ),
    ]);
    final serverCalls = <String>[];
    final web = FakeWebAuth();
    final client = MetaClient(http: Dio()..httpClientAdapter = platforms, webAuth: web, server: fakeServer(serverCalls));
    final account = await client.connect(config);
    expect(web.opened!.host, 'www.facebook.com');
    expect(web.opened!.queryParameters['scope'], contains('instagram_content_publish'));
    expect(web.opened!.queryParameters['redirect_uri'], config.redirectUri);
    expect(web.scheme, 'rv24');
    expect(serverCalls.single, contains('the-code'));
    expect(account.name, 'My Page · @me');
    expect(account.str('pageToken'), 'page-token');
    expect(account.str('userToken'), 'long-user');
    expect(account.str('appId'), '111');
    expect(account.covers(SocialPlatform.instagram), isTrue);
    expect(platforms.sent.single.uri.queryParameters['access_token'], 'long-user');
  });

  test('with a Login for Business configuration, Meta login sends config_id instead of scopes', () async {
    final platforms = FakePlatforms([
      (
        'GET',
        '/me/accounts',
        (o) => json(200, {
          'data': [
            {'id': 'p1', 'name': 'My Page', 'access_token': 'page-token'},
          ],
        }),
      ),
    ]);
    final web = FakeWebAuth();
    final client = MetaClient(http: Dio()..httpClientAdapter = platforms, webAuth: web, server: fakeServer([]));
    final account = await client.connect(
      SocialConfig(redirectUri: config.redirectUri, metaAppId: '111', metaConfigId: 'cfg-1', meta: true),
    );
    expect(web.opened!.queryParameters['config_id'], 'cfg-1');
    expect(web.opened!.queryParameters['override_default_response_type'], 'true');
    expect(web.opened!.queryParameters.containsKey('scope'), isFalse);
    expect(account.covers(SocialPlatform.instagram), isFalse);
    expect(account.covers(SocialPlatform.facebook), isTrue);
  });

  test('a Reel goes to Instagram: container, upload, wait, publish', () async {
    final (path, bytes) = await videoFile(300000);
    var checks = 0;
    final platforms = FakePlatforms([
      ('POST', '/ig1/media_publish', (o) => json(200, {'id': 'm1'})),
      ('POST', '/ig1/media', (o) => json(200, {'id': 'c1', 'uri': 'https://rupload.facebook.com/ig-api-upload/v23.0/c1'})),
      ('POST', 'rupload.facebook.com', (o) => json(200, {'success': true})),
      ('GET', '/c1', (o) => json(200, {'status_code': ++checks < 2 ? 'IN_PROGRESS' : 'FINISHED'})),
      ('GET', '/m1', (o) => json(200, {'permalink': 'https://www.instagram.com/reel/abc/'})),
    ]);
    final client = MetaClient(
      http: Dio()..httpClientAdapter = platforms,
      webAuth: FakeWebAuth(),
      server: fakeServer([]),
      pollEvery: Duration.zero,
    );
    final account = SocialAccount(
      service: SocialService.meta,
      name: 'p',
      data: {'pageId': 'p1', 'pageToken': 'pt', 'igId': 'ig1'},
    );
    final progress = <double>[];
    final outcome = await client.publish(
      SocialPlatform.instagram,
      account,
      PublishRequest(
        path: path,
        facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes),
        caption: 'Hi #rv24',
      ),
      progress.add,
    );
    expect(outcome.url, 'https://www.instagram.com/reel/abc/');
    expect(outcome.id, 'm1');
    final upload = platforms.sent.firstWhere((s) => s.uri.host == 'rupload.facebook.com');
    expect(upload.bytes, bytes);
    expect(upload.headers['Authorization'], 'OAuth pt');
    expect(upload.headers['file_size'], '$bytes');
    expect(platforms.sent.first.uri.queryParameters['media_type'], 'REELS');
    expect(platforms.sent.first.uri.queryParameters['caption'], 'Hi #rv24');
    expect(progress.last, closeTo(1, 0.01));
  });

  group('a refused Instagram upload', () {
    ResponseBody refusal([String message = 'Request processing failed']) => json(400, {
      'debug_info': {'retriable': false, 'type': 'ProcessingFailedError', 'message': message},
    });

    Future<PublishOutcome> post(FakePlatforms platforms, String path, int bytes) =>
        MetaClient(
          http: Dio()..httpClientAdapter = platforms,
          webAuth: FakeWebAuth(),
          server: fakeServer([]),
          pollEvery: Duration.zero,
          retryPause: Duration.zero,
        ).publish(
          SocialPlatform.instagram,
          SocialAccount(
            service: SocialService.meta,
            name: 'p',
            data: {'pageId': 'p1', 'pageToken': 'pt', 'igId': 'ig1'},
          ),
          PublishRequest(
            path: path,
            facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes),
            caption: '',
          ),
          (_) {},
        );

    List<(String, String, Reply)> routes(Reply upload) => [
      ('POST', '/ig1/media_publish', (o) => json(200, {'id': 'm1'})),
      (
        'POST',
        '/ig1/media',
        (o) => json(200, {'id': 'c1', 'uri': 'https://rupload.facebook.com/ig-api-upload/v23.0/c1'}),
      ),
      ('POST', 'rupload.facebook.com', upload),
      ('GET', '/c1', (o) => json(200, {'status_code': 'FINISHED'})),
      ('GET', '/m1', (o) => json(200, {'permalink': 'https://www.instagram.com/reel/abc/'})),
    ];

    test('is sent again into the same container, and goes through', () async {
      final (path, bytes) = await videoFile(1000);
      var tries = 0;
      final platforms = FakePlatforms(routes((o) => ++tries < 3 ? refusal() : json(200, {'success': true})));
      final outcome = await post(platforms, path, bytes);
      expect(outcome.url, 'https://www.instagram.com/reel/abc/');
      final uploads = platforms.sent.where((s) => s.uri.host == 'rupload.facebook.com').toList();
      expect(uploads, hasLength(3));
      expect(uploads.every((u) => u.uri.path.endsWith('/c1') && u.bytes == bytes), isTrue);
      expect(platforms.sent.where((s) => s.uri.path.endsWith('/ig1/media')), hasLength(1));
    });

    test("says it was the upload, how often it was tried, and Meta's reason", () async {
      final (path, bytes) = await videoFile(1000);
      final platforms = FakePlatforms(routes((o) => refusal()));
      await expectLater(
        post(platforms, path, bytes),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            "Instagram upload: Meta's server refused the video 4 times (Request processing failed). "
                'Try again in a few minutes.',
          ),
        ),
      );
      expect(platforms.sent.where((s) => s.uri.host == 'rupload.facebook.com'), hasLength(MetaClient.uploadAttempts));
    });

    test('is not sent again when the login was refused', () async {
      final (path, bytes) = await videoFile(1000);
      final platforms = FakePlatforms(
        routes((o) => refusal('{"success":false,"error":{"message":"unauthorized user request"}}')),
      );
      await expectLater(
        post(platforms, path, bytes),
        throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('unauthorized user request'))),
      );
      expect(platforms.sent.where((s) => s.uri.host == 'rupload.facebook.com'), hasLength(1));
    });
  });

  test('a reply in an unknown shape is shown rather than dropped', () async {
    final dio = Dio()..httpClientAdapter = FakePlatforms([('GET', 'odd', (o) => json(400, {'code': 2207026, 'why': 'odd'}))]);
    await expectLater(
      platformCall('Instagram', () => dio.get<dynamic>('https://graph.facebook.com/odd')),
      throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('2207026'))),
    );
  });

  test('a vertical clip goes to the Facebook Page as a Reel', () async {
    final (path, bytes) = await videoFile(1000);
    final platforms = FakePlatforms([
      (
        'POST',
        'upload_phase=start',
        (o) => json(200, {'video_id': 'v1', 'upload_url': 'https://rupload.facebook.com/video-upload/v23.0/v1'}),
      ),
      ('POST', 'rupload.facebook.com', (o) => json(200, {'success': true})),
      ('POST', 'upload_phase=finish', (o) => json(200, {'success': true})),
    ]);
    final client = MetaClient(http: Dio()..httpClientAdapter = platforms, webAuth: FakeWebAuth(), server: fakeServer([]));
    final outcome = await client.publish(
      SocialPlatform.facebook,
      const SocialAccount(service: SocialService.meta, name: 'p', data: {'pageId': 'p1', 'pageToken': 'pt'}),
      PublishRequest(
        path: path,
        facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes),
        caption: 'Hello',
      ),
      (_) {},
    );
    expect(outcome.url, 'https://www.facebook.com/reel/v1');
    expect(outcome.id, 'v1');
    expect(platforms.sent.last.uri.queryParameters['description'], 'Hello');
    expect(platforms.sent.last.uri.queryParameters['video_state'], 'PUBLISHED');
  });

  test('YouTube: a resumable session, then the bytes; vertical clips are Shorts', () async {
    final (path, bytes) = await videoFile(5000);
    final platforms = FakePlatforms([
      (
        'POST',
        'upload/youtube/v3/videos',
        (o) => json(
          200,
          {},
          headers: {
            'location': ['https://www.googleapis.com/upload/youtube/v3/videos?upload_id=u1'],
          },
        ),
      ),
      ('PUT', 'upload_id=u1', (o) => json(200, {'id': 'yt1'})),
    ]);
    final client = YouTubeClient(http: Dio()..httpClientAdapter = platforms, webAuth: FakeWebAuth(), server: fakeServer([]));
    final outcome = await client.publish(
      SocialPlatform.youtube,
      const SocialAccount(service: SocialService.youtube, name: 'c', data: {'accessToken': 'ya'}),
      PublishRequest(
        path: path,
        facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes),
        caption: 'My reaction\nmore text',
        youtubePrivacy: 'unlisted',
      ),
      (_) {},
    );
    expect(outcome.url, 'https://youtube.com/shorts/yt1');
    expect(outcome.id, 'yt1');
    expect(outcome.note, 'Uploaded as unlisted.');
    expect(platforms.sent.first.headers['X-Upload-Content-Length'], '$bytes');
    expect(platforms.sent.last.bytes, bytes);
    expect(platforms.sent.last.headers['Authorization'], 'Bearer ya');
  });

  test('YouTube login uses PKCE and the reversed client id scheme', () async {
    final platforms = FakePlatforms([
      ('POST', 'oauth2.googleapis.com/token', (o) => json(200, {'access_token': 'ya', 'refresh_token': 'r', 'expires_in': 3599})),
      (
        'GET',
        'youtube/v3/channels',
        (o) => json(200, {
          'items': [
            {
              'snippet': {'title': 'My Channel'},
            },
          ],
        }),
      ),
    ]);
    final web = FakeWebAuth();
    final client = YouTubeClient(http: Dio()..httpClientAdapter = platforms, webAuth: web, server: fakeServer([]));
    final account = await client.connect(config);
    expect(web.scheme, 'com.googleusercontent.apps.123-abc');
    expect(web.opened!.queryParameters['code_challenge_method'], 'S256');
    expect(account.name, 'My Channel');
    expect(account.str('refreshToken'), 'r');
  });

  test('X: chunked upload, wait for processing, then the post', () async {
    final (path, bytes) = await videoFile(XClient.chunk * 2 + 10);
    var status = 0;
    final platforms = FakePlatforms([
      (
        'POST',
        'media/upload/initialize',
        (o) => json(200, {
          'data': {'id': 'mx'},
        }),
      ),
      ('POST', 'media/upload/mx/append', (o) => json(204, {})),
      (
        'POST',
        'media/upload/mx/finalize',
        (o) => json(200, {
          'data': {
            'id': 'mx',
            'processing_info': {'state': 'pending'},
          },
        }),
      ),
      (
        'GET',
        'command=STATUS',
        (o) => json(200, {
          'data': {
            'processing_info': {'state': ++status < 2 ? 'in_progress' : 'succeeded'},
          },
        }),
      ),
      (
        'POST',
        '/2/tweets',
        (o) => json(201, {
          'data': {'id': 't1'},
        }),
      ),
    ]);
    final client = XClient(
      http: Dio()..httpClientAdapter = platforms,
      webAuth: FakeWebAuth(),
      server: fakeServer([]),
      pollEvery: Duration.zero,
    );
    final outcome = await client.publish(
      SocialPlatform.x,
      const SocialAccount(service: SocialService.x, name: '@me', data: {'accessToken': 'xa'}),
      PublishRequest(
        path: path,
        facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes),
        caption: 'Watch this',
      ),
      (_) {},
    );
    expect(outcome.url, 'https://x.com/i/web/status/t1');
    expect(outcome.id, 't1');
    expect(platforms.sent.where((s) => s.uri.path.endsWith('/append')).length, 3);
    expect(XClient.length(XClient.postText('a' * 300)), 280);
  });

  group('X when the connection drops', () {
    ResponseBody reset(RequestOptions o) => throw const SocketException('Connection reset by peer');

    List<(String, String, Reply)> routes({required Reply append, required Reply post}) => [
      (
        'POST',
        'media/upload/initialize',
        (o) => json(200, {
          'data': {'id': 'mx'},
        }),
      ),
      ('POST', 'media/upload/mx/append', append),
      (
        'POST',
        'media/upload/mx/finalize',
        (o) => json(200, {
          'data': {'id': 'mx'},
        }),
      ),
      ('POST', '/2/tweets', post),
    ];

    Future<PublishOutcome> post(FakePlatforms platforms) async {
      final (path, bytes) = await videoFile(XClient.chunk * 2 + 10);
      return XClient(
        http: Dio()..httpClientAdapter = platforms,
        webAuth: FakeWebAuth(),
        server: fakeServer([]),
        pollEvery: Duration.zero,
        retryPause: Duration.zero,
      ).publish(
        SocialPlatform.x,
        const SocialAccount(service: SocialService.x, name: '@me', data: {'accessToken': 'xa'}),
        PublishRequest(
          path: path,
          facts: VideoFacts(width: 1080, height: 1920, durationSec: 37, bytes: bytes),
          caption: 'Watch this',
        ),
        (_) {},
      );
    }

    Iterable<Sent> appends(FakePlatforms p) => p.sent.where((s) => s.uri.path.endsWith('/append'));

    test('a piece whose connection dropped is sent again, whole', () async {
      var tries = 0;
      final platforms = FakePlatforms(
        routes(
          append: (o) => ++tries == 2 ? reset(o) : json(204, {}),
          post: (o) => json(201, {
            'data': {'id': 't1'},
          }),
        ),
      );
      final outcome = await post(platforms);
      expect(outcome.url, 'https://x.com/i/web/status/t1');
      // Three pieces, the second one twice, each time in full.
      expect(appends(platforms).map((s) => s.bytes > XClient.chunk), [true, true, true, false]);
    });

    test('gives up after a few tries, with a plain reason', () async {
      final platforms = FakePlatforms(routes(append: reset, post: (o) => json(201, {})));
      await expectLater(
        post(platforms),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            'The connection to X dropped (Connection reset by peer). Check your connection and try again.',
          ),
        ),
      );
      expect(appends(platforms), hasLength(XClient.attempts));
      expect(platforms.sent.where((s) => s.uri.path.endsWith('/tweets')), isEmpty);
    });

    test('the post itself is sent once, so it never appears twice', () async {
      final platforms = FakePlatforms(routes(append: (o) => json(204, {}), post: reset));
      await expectLater(post(platforms), throwsA(isA<SocialException>()));
      expect(platforms.sent.where((s) => s.uri.path.endsWith('/tweets')), hasLength(1));
    });

    test('a server fault is tried again; a refusal is not', () {
      DioException failed(int? status, {Object? error}) {
        final o = RequestOptions();
        return DioException(
          requestOptions: o,
          response: status == null ? null : Response<dynamic>(requestOptions: o, statusCode: status),
          error: error,
        );
      }

      expect(XClient.failedForNow(failed(503)), isTrue);
      expect(XClient.failedForNow(failed(408)), isTrue);
      expect(XClient.failedForNow(failed(null, error: const SocketException('Connection reset by peer'))), isTrue);
      expect(XClient.failedForNow(failed(400)), isFalse);
      expect(XClient.failedForNow(failed(402)), isFalse);
      expect(XClient.failedForNow(failed(429)), isFalse);
    });
  });

  group('TikTok login', () {
    final login = FakeWebAuth();
    final platforms = FakePlatforms([
      ('GET', '/user/info/', (o) => json(200, {
        'data': {'user': {'display_name': 'Test creator'}},
      })),
    ]);

    TikTokClient client({String? grant}) {
      final server = DownloadApi(
        baseUrl: 'https://rv24.example.com',
        token: 'test',
        dio: Dio()..httpClientAdapter = FakePlatforms([
          ('GET', '/v1/social/config', (o) => json(200, {
            'redirect_uri': config.redirectUri, 'tiktok': true, 'tiktok_client_key': 'tk',
          })),
          ('POST', '/v1/social/tiktok/token', (o) => json(200, {
            'access_token': 'tt', 'refresh_token': 'tr', 'open_id': 'oid', 'scope': grant, 'expires_in': 86400,
          })),
          ('POST', '/v1/social/tiktok/refresh', (o) => json(200, {
            'access_token': 'tt2', 'expires_in': 86400,
          })),
        ]),
      );
      return TikTokClient(http: Dio()..httpClientAdapter = platforms, webAuth: login, server: server);
    }

    test('default login requests only profile and draft upload and preserves both on refresh', () async {
      final tk = client();
      final account = await tk.connect(config);
      final request = login.opened!;
      expect(request.host, 'www.tiktok.com');
      expect(request.queryParameters['scope'], 'user.info.basic,video.upload');
      expect(request.queryParameters['redirect_uri'], config.redirectUri);
      expect(request.queryParameters['state'], startsWith('tiktok-'));
      expect(account.str('scope'), 'user.info.basic,video.upload');
      final expired = account.copyWith(data: {...account.data, 'expiresAt': 0});
      final refreshed = await tk.fresh(expired, config);
      expect(refreshed.connectionId, account.connectionId);
      expect(refreshed.str('scope'), account.str('scope'));
      expect(refreshed.str('accessToken'), 'tt2');
      expect(refreshed.str('refreshToken'), 'tr');
    });

    test('analytics requires opt-in and only granted scopes are saved', () async {
      FlutterSecureStorage.setMockInitialValues({});
      const granted = 'user.info.basic,video.upload,user.info.stats';
      final tk = client(grant: granted);
      final hub = SocialHub(clients: {SocialService.tiktok: tk}, store: SocialTokenStore(), server: tk.server);
      await hub.connect(SocialService.tiktok, tiktokStats: true);
      expect(login.opened!.queryParameters['scope'], 'user.info.basic,video.upload,user.info.stats,video.list');
      expect((await hub.accounts())[SocialService.tiktok]!.str('scope'), granted);
    });

    test('a basic-only grant is not saved as a posting connection', () async {
      final tk = client(grant: 'user.info.basic');
      await expectLater(
        tk.connect(config),
        throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('video uploads'))),
      );
    });
  });

  test('TikTok: one piece up to 64 MB, 10 MB pieces above, sent to the inbox', () async {
    expect(TikTokClient.pieces(1000), (1000, 1));
    expect(TikTokClient.pieces(100 * 1024 * 1024), (10 * 1024 * 1024, 10));
    final (path, bytes) = await videoFile(2048);
    final platforms = FakePlatforms([
      (
        'POST',
        'inbox/video/init',
        (o) => json(200, {
          'data': {'publish_id': 'pub1', 'upload_url': 'https://open-upload.tiktokapis.com/video/?id=1'},
          'error': {'code': 'ok'},
        }),
      ),
      ('PUT', 'open-upload.tiktokapis.com', (o) => json(201, {})),
      (
        'POST',
        'status/fetch',
        (o) => json(200, {
          'data': {'status': 'SEND_TO_USER_INBOX'},
          'error': {'code': 'ok'},
        }),
      ),
    ]);
    final client = TikTokClient(http: Dio()..httpClientAdapter = platforms, webAuth: FakeWebAuth(), server: fakeServer([]));
    final outcome = await client.publish(
      SocialPlatform.tiktok,
      const SocialAccount(service: SocialService.tiktok, name: 't', data: {'accessToken': 'tt'}),
      PublishRequest(path: path, facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes), caption: ''),
      (_) {},
    );
    expect(outcome.note, TikTokClient.inInbox);
    final upload = platforms.sent.firstWhere((s) => s.method == 'PUT');
    expect(upload.headers['Content-Range'], 'bytes 0-2047/2048');
    expect(upload.bytes, 2048);
  });

  group('TikTok asks whether the video reached the inbox', () {
    Future<PublishOutcome> post(FakePlatforms platforms, {Duration waitAtMost = const Duration(minutes: 1)}) async {
      final (path, bytes) = await videoFile(2048);
      return TikTokClient(
        http: Dio()..httpClientAdapter = platforms,
        webAuth: FakeWebAuth(),
        server: fakeServer([]),
        pollEvery: Duration.zero,
        waitAtMost: waitAtMost,
      ).publish(
        SocialPlatform.tiktok,
        const SocialAccount(service: SocialService.tiktok, name: 't', data: {'accessToken': 'tt'}),
        PublishRequest(path: path, facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes), caption: ''),
        (_) {},
      );
    }

    FakePlatforms tiktok(Reply status) => FakePlatforms([
      (
        'POST',
        'inbox/video/init',
        (o) => json(200, {
          'data': {'publish_id': 'v_inbox_file~v2.1', 'upload_url': 'https://open-upload.tiktokapis.com/video/?id=1'},
          'error': {'code': 'ok'},
        }),
      ),
      ('PUT', 'open-upload.tiktokapis.com', (o) => json(201, {})),
      ('POST', 'status/fetch', status),
    ]);

    ResponseBody state(String status, {String? reason}) => json(200, {
      'data': {'status': status, 'fail_reason': ?reason},
      'error': {'code': 'ok'},
    });

    Iterable<Sent> questions(FakePlatforms p) => p.sent.where((s) => s.uri.path.endsWith('/status/fetch/'));

    test('waits while TikTok processes the video, then says it is in the inbox', () async {
      var asked = 0;
      final platforms = tiktok((o) {
        expect(o.data, {'publish_id': 'v_inbox_file~v2.1'});
        return state(++asked < 3 ? 'PROCESSING_UPLOAD' : 'SEND_TO_USER_INBOX');
      });
      expect((await post(platforms)).note, TikTokClient.inInbox);
      expect(questions(platforms), hasLength(3));
      expect(questions(platforms).first.headers['Authorization'], 'Bearer tt');
    });

    test("TikTok's refusal is a failed post, with its reason in words", () async {
      final platforms = tiktok((o) => state('FAILED', reason: 'duration_check_failed'));
      await expectLater(
        post(platforms),
        throwsA(
          isA<SocialException>().having((e) => e.message, 'message', "TikTok didn't take the video (duration check failed)."),
        ),
      );
      expect(TikTokClient.refused('auth_removed').needsReconnect, isTrue);
    });

    test('when the question itself fails, the uploaded video still counts as sent', () async {
      final platforms = tiktok(
        (o) => json(403, {
          'error': {'code': 'scope_not_authorized', 'message': 'The user did not authorize the scope.'},
        }),
      );
      final outcome = await post(platforms);
      expect(
        outcome.note,
        "Uploaded, but TikTok didn't say whether it reached your inbox (The user did not authorize the scope.). "
        'Check your TikTok inbox.',
      );
      expect(questions(platforms), hasLength(1));
    });

    test('stops asking after a while and says TikTok is still processing it', () async {
      final platforms = tiktok((o) => state('PROCESSING_UPLOAD'));
      final outcome = await post(platforms, waitAtMost: Duration.zero);
      expect(outcome.note, startsWith('Uploaded. TikTok is still processing it'));
    });
  });

  test('posting to several platforms: one failing does not stop the others', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SocialTokenStore();
    await store.save(
      const SocialAccount(service: SocialService.meta, name: 'p', data: {'pageId': 'p1', 'pageToken': 'pt'}),
    );
    await store.save(
      SocialAccount(
        service: SocialService.tiktok,
        name: 't',
        data: {'accessToken': 'old', 'refreshToken': 'tr', 'expiresAt': DateTime(2020).millisecondsSinceEpoch},
      ),
    );
    final (path, bytes) = await videoFile(500);
    final platforms = FakePlatforms([
      (
        'POST',
        'upload_phase=start',
        (o) => json(400, {
          'error': {'message': 'Invalid parameter'},
        }),
      ),
      (
        'POST',
        'inbox/video/init',
        (o) => json(200, {
          'data': {'publish_id': 'p', 'upload_url': 'https://open-upload.tiktokapis.com/video/?id=1'},
          'error': {'code': 'ok'},
        }),
      ),
      ('PUT', 'open-upload.tiktokapis.com', (o) => json(201, {})),
    ]);
    final http = Dio()..httpClientAdapter = platforms;
    final server = fakeServer([]);
    final hub = SocialHub(
      clients: {
        SocialService.meta: MetaClient(http: http, webAuth: FakeWebAuth(), server: server),
        SocialService.tiktok: TikTokClient(http: http, webAuth: FakeWebAuth(), server: server),
      },
      store: store,
      server: server,
    );
    final updates = <SocialPlatform, List<PublishState>>{};
    final results = await hub.publish(
      [SocialPlatform.facebook, SocialPlatform.tiktok],
      PublishRequest(path: path, facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes), caption: 'x'),
      (p, s) => (updates[p] ??= []).add(s.state),
    );
    expect(results[SocialPlatform.facebook]!.state, PublishState.failed);
    expect(results[SocialPlatform.facebook]!.error, 'Facebook: Invalid parameter');
    expect(results[SocialPlatform.tiktok]!.state, PublishState.done);
    // The expired TikTok token was refreshed through the server and saved.
    expect((await store.readAll())[SocialService.tiktok]!.str('accessToken'), 'tt2');
    final tiktokInit = platforms.sent.firstWhere((s) => s.uri.path.contains('inbox'));
    expect(tiktokInit.headers['Authorization'], 'Bearer tt2');
    expect(updates[SocialPlatform.tiktok]!.first, PublishState.waiting);
  });

  test('accounts survive a round trip through the Keychain', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SocialTokenStore();
    await store.save(const SocialAccount(service: SocialService.x, name: '@me', data: {'accessToken': 'a'}));
    final all = await store.readAll();
    expect(all.keys, [SocialService.x]);
    expect(all[SocialService.x]!.name, '@me');
    await store.delete(SocialService.x);
    expect(await store.readAll(), isEmpty);
  });

  test('vertical facts helper', () => expect(vertical.vertical, isTrue));

  test('failures without a readable error say what kind of failure it was', () async {
    final dio = Dio()..httpClientAdapter = FakePlatforms([]);
    Future<void> failing() => platformCall('Facebook', () async {
      throw DioException(
        requestOptions: RequestOptions(path: '/x'),
        type: DioExceptionType.unknown,
        error: const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
      );
    });
    await expectLater(
      failing(),
      throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('CERTIFICATE_VERIFY_FAILED'))),
    );
    await expectLater(
      platformCall('Facebook', () => dio.get<dynamic>('https://graph.facebook.com/nothing')),
      throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('no route'))),
    );
  });

  test('a login step on the server that fails is reported for that platform', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final serverDio = Dio()
      ..httpClientAdapter = FakePlatforms([
        ('GET', '/v1/social/config', (o) => json(200, {'redirect_uri': config.redirectUri, 'meta': true, 'meta_app_id': '111'})),
        ('POST', '/v1/social/meta/token', (o) => json(502, {'detail': 'Error validating client secret.'})),
      ]);
    final server = DownloadApi(baseUrl: 'https://rv24.example.com', token: 't', dio: serverDio);
    final hub = SocialHub(
      clients: {SocialService.meta: MetaClient(http: Dio(), webAuth: FakeWebAuth(), server: server)},
      store: SocialTokenStore(),
      server: server,
    );
    await expectLater(
      hub.connect(SocialService.meta),
      throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('Error validating client secret'))),
    );
  });

  test("Facebook's text/javascript replies are read as JSON", () async {
    ResponseBody javascript(Object body) => ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: ['text/javascript; charset=UTF-8'],
      },
    );
    final platforms = FakePlatforms([
      (
        'GET',
        '/me/accounts',
        (o) => javascript({
          'data': [
            {
              'id': 'p1',
              'name': 'My Page',
              'access_token': 'page-token',
              'instagram_business_account': {'id': 'ig1', 'username': 'me'},
            },
          ],
        }),
      ),
    ]);
    final http = platformDio()..httpClientAdapter = platforms;
    final client = MetaClient(http: http, webAuth: FakeWebAuth(), server: fakeServer([]));
    final account = await client.connect(config);
    expect(account.name, 'My Page · @me');
    expect(account.str('igId'), 'ig1');
  });

  test('the server is kept awake while a login is open', () async {
    FlutterSecureStorage.setMockInitialValues({});
    var pings = 0;
    final serverDio = Dio()
      ..httpClientAdapter = FakePlatforms([
        ('GET', '/v1/social/config', (o) => json(200, {'redirect_uri': config.redirectUri, 'meta': true, 'meta_app_id': '111'})),
        (
          'GET',
          '/v1/health',
          (o) {
            pings++;
            return json(200, {'ok': true, 'yt_dlp': 'x', 'ffmpeg': true});
          },
        ),
        ('POST', '/v1/social/meta/token', (o) => json(200, {'access_token': 'long'})),
      ]);
    final server = DownloadApi(baseUrl: 'https://rv24.example.com', token: 't', dio: serverDio);
    final platforms = FakePlatforms([
      (
        'GET',
        '/me/accounts',
        (o) => json(200, {
          'data': [
            {'id': 'p1', 'name': 'My Page', 'access_token': 'pt'},
          ],
        }),
      ),
    ]);
    final hub = SocialHub(
      clients: {
        SocialService.meta: MetaClient(http: Dio()..httpClientAdapter = platforms, webAuth: SlowWebAuth(), server: server),
      },
      store: SocialTokenStore(),
      server: server,
      keepAwakeEvery: const Duration(milliseconds: 20),
    );
    await hub.connect(SocialService.meta);
    expect(pings, greaterThan(1));
    final after = pings;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(pings, after, reason: 'pinging stops when the login is done');
  });

  group('a Facebook video longer than a Reel', () {
    const account = SocialAccount(
      service: SocialService.meta,
      name: 'p',
      data: {'pageId': 'p1', 'pageToken': 'pt', 'userToken': 'ut', 'appId': '111'},
    );

    Future<PublishOutcome> post(FakePlatforms platforms, String path, int bytes, {SocialAccount who = account}) =>
        MetaClient(
          http: Dio()..httpClientAdapter = platforms,
          webAuth: FakeWebAuth(),
          server: fakeServer([]),
          retryPause: Duration.zero,
        ).publish(
          SocialPlatform.facebook,
          who,
          PublishRequest(
            path: path,
            facts: VideoFacts(width: 1080, height: 1920, durationSec: 111, bytes: bytes),
            caption: 'Long one',
          ),
          (_) {},
        );

    test('goes through an upload session, then becomes a Page video', () async {
      final (path, bytes) = await videoFile(5000);
      Map<dynamic, dynamic>? published;
      final platforms = FakePlatforms([
        ('POST', '/111/uploads', (o) => json(200, {'id': 'upload:abc?sig=s1'})),
        ('POST', 'upload:abc', (o) => json(200, {'h': 'handle-1'})),
        (
          'POST',
          '/p1/videos',
          (o) {
            published = o.data as Map;
            return json(200, {'id': 'v9'});
          },
        ),
      ]);
      final outcome = await post(platforms, path, bytes);
      expect(outcome.url, 'https://www.facebook.com/p1/videos/v9');
      expect(outcome.id, 'v9');
      final session = platforms.sent.first;
      expect(session.uri.queryParameters, containsPair('file_length', '$bytes'));
      expect(session.uri.queryParameters, containsPair('access_token', 'ut'));
      final upload = platforms.sent[1];
      expect(upload.uri.host, 'graph.facebook.com');
      expect(upload.uri.queryParameters['sig'], 's1');
      expect(upload.headers['Authorization'], 'OAuth ut');
      expect(upload.headers['file_offset'], '0');
      expect(upload.bytes, bytes);
      expect(published, containsPair('fbuploader_video_file_chunk', 'handle-1'));
      expect(published, containsPair('access_token', 'pt'));
      expect(published, containsPair('description', 'Long one'));
      expect(platforms.sent.any((s) => s.uri.host == 'graph-video.facebook.com'), isFalse);
    });

    test('when the connection drops, it asks how much arrived and sends the rest', () async {
      final (path, bytes) = await videoFile(5000);
      var tries = 0;
      final platforms = FakePlatforms([
        ('POST', '/111/uploads', (o) => json(200, {'id': 'upload:abc'})),
        ('GET', 'upload:abc', (o) => json(200, {'id': 'upload:abc', 'file_offset': 4000})),
        (
          'POST',
          'upload:abc',
          (o) => ++tries == 1 ? throw const SocketException('Connection reset by peer') : json(200, {'h': 'handle-1'}),
        ),
        ('POST', '/p1/videos', (o) => json(200, {'id': 'v9'})),
      ]);
      final outcome = await post(platforms, path, bytes);
      expect(outcome.id, 'v9');
      final uploads = platforms.sent.where((s) => s.method == 'POST' && s.uri.path.contains('upload:')).toList();
      expect(uploads, hasLength(2));
      expect(uploads.last.headers['file_offset'], '4000');
      expect(uploads.last.bytes, bytes - 4000);
    });

    test('a login from before this change is asked to reconnect, and nothing is sent', () async {
      final (path, bytes) = await videoFile(1000);
      final platforms = FakePlatforms([]);
      await expectLater(
        post(
          platforms,
          path,
          bytes,
          who: const SocialAccount(service: SocialService.meta, name: 'p', data: {'pageId': 'p1', 'pageToken': 'pt'}),
        ),
        throwsA(
          isA<SocialException>()
              .having((e) => e.needsReconnect, 'needsReconnect', isTrue)
              .having((e) => e.message, 'message', contains('reconnect Instagram & Facebook')),
        ),
      );
      expect(platforms.sent, isEmpty);
    });

    test('the app id is added to a login that lacks it', () async {
      final client = MetaClient(http: Dio(), webAuth: FakeWebAuth(), server: fakeServer([]));
      const old = SocialAccount(service: SocialService.meta, name: 'p', data: {'pageId': 'p1', 'pageToken': 'pt'});
      expect((await client.fresh(old, config)).str('appId'), '111');
      expect(identical(await client.fresh(account, config), account), isTrue);
    });
  });

  group("X's count", () {
    test('links are 23, emoji 2 however they are built, other alphabets mostly 1', () {
      expect(XClient.length('hello'), 5);
      expect(XClient.length('https://example.com/a/very/long/path/that/goes/on/and/on'), 23);
      expect(XClient.length('see github.com.'), 4 + 23 + 1);
      expect(XClient.length('x.com'), 23);
      expect(XClient.length('Node.mp4 v2.0 e.g.'), 'Node.mp4 v2.0 e.g.'.length);
      expect(XClient.length('😀'), 2);
      expect(XClient.length('👍🏽'), 2);
      expect(XClient.length('👨‍👩‍👧'), 2);
      expect(XClient.length('🇳🇬🇬🇧'), 4);
      expect(XClient.length('❤️'), 2);
      expect(XClient.length('café — it’s'), 11);
      expect(XClient.length('…•'), 4);
      expect(XClient.length('日本'), 4);
      expect(XClient.length('a\nb'), 3);
    });

    test('a caption that fits is left alone', () {
      final caption = 'a' * 280;
      expect(XClient.postText(' $caption \n'), caption);
    });

    test('a long caption is cut after a word, never inside a link, and fits', () {
      final words = '${'word ' * 60}#tag https://example.com/page';
      final cut = XClient.postText(words);
      expect(XClient.length(cut), lessThanOrEqualTo(280));
      expect(cut, endsWith('word…'));
      final linkAtEdge = '${'a ' * 130}https://example.com/abcdef more';
      final cut2 = XClient.postText(linkAtEdge);
      expect(cut2, isNot(contains('http')));
      expect(cut2, endsWith('a…'));
      final emoji = XClient.postText('😀' * 150);
      expect(XClient.length(emoji), 280);
      expect(emoji, endsWith('😀…'));
    });
  });

  group('X refusing the text as too long', () {
    List<(String, String, Reply)> routes(Reply post) => [
      (
        'POST',
        'media/upload/initialize',
        (o) => json(200, {
          'data': {'id': 'mx'},
        }),
      ),
      ('POST', 'media/upload/mx/append', (o) => json(204, {})),
      (
        'POST',
        'media/upload/mx/finalize',
        (o) => json(200, {
          'data': {'id': 'mx'},
        }),
      ),
      ('POST', '/2/tweets', post),
    ];

    Future<PublishOutcome> post(FakePlatforms platforms, String caption) async {
      final (path, bytes) = await videoFile(100);
      return XClient(
        http: Dio()..httpClientAdapter = platforms,
        webAuth: FakeWebAuth(),
        server: fakeServer([]),
        pollEvery: Duration.zero,
        retryPause: Duration.zero,
      ).publish(
        SocialPlatform.x,
        const SocialAccount(service: SocialService.x, name: '@me', data: {'accessToken': 'xa'}),
        PublishRequest(
          path: path,
          facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes),
          caption: caption,
        ),
        (_) {},
      );
    }

    ResponseBody refusal(String detail) => json(403, {'title': 'Forbidden', 'detail': detail, 'status': 403});

    test('sends a shorter text once, and it posts', () async {
      final texts = <String>[];
      final platforms = FakePlatforms(
        routes((o) {
          texts.add((o.data as Map)['text'] as String);
          return texts.length == 1
              ? refusal('This account cannot create Posts longer than 280 characters. Shorten the text.')
              : json(201, {
                  'data': {'id': 't2'},
                });
        }),
      );
      final outcome = await post(platforms, 'word ' * 55);
      expect(outcome.id, 't2');
      expect(texts, hasLength(2));
      expect(XClient.length(texts.last), lessThanOrEqualTo(XClient.shorterLimit));
      expect(texts.last.length, lessThan(texts.first.length));
    });

    test('any other refusal is not sent again', () async {
      var posts = 0;
      final platforms = FakePlatforms(
        routes((o) {
          posts++;
          return refusal('You are not allowed to create a Tweet with duplicate content.');
        }),
      );
      await expectLater(
        post(platforms, 'word ' * 55),
        throwsA(isA<SocialException>().having((e) => e.message, 'message', contains('duplicate content'))),
      );
      expect(posts, 1);
    });
  });
}

/// A login that takes a while, as when you create a Page in the middle of it.
class SlowWebAuth extends FakeWebAuth {
  @override
  Future<Uri> authenticate(Uri url, {required String callbackScheme}) async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    return super.authenticate(url, callbackScheme: callbackScheme);
  }
}
