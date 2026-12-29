import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/meta_client.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_models.dart';

import 'social_test.dart' show FakePlatforms, FakeWebAuth, fakeServer, json, videoFile;

void main() {
  const account = SocialAccount(
    service: SocialService.meta,
    name: 'Test page',
    data: {'pageId': 'page', 'igId': 'ig', 'pageToken': 'page-secret', 'appId': '111', 'userToken': 'user-secret'},
  );
  const coverUrl = 'https://example.org/temporary/cover.jpg?sig=a%2Fb&expires=999';
  final jpeg = Uint8List.fromList([255, 216, 1, 2, 255, 217]);
  late String path;
  late MetaClient client;
  late FakePlatforms api;
  late List<String> checkpoints;
  late List<String> statuses;
  late ResponseBody Function() thumbReply;
  late ResponseBody Function() containerReply;
  late Map<String, dynamic>? container;
  late FormData? thumbnail;

  setUp(() async {
    final video = await videoFile(100);
    path = video.$1;
    addTearDown(() => File(path).parent.delete(recursive: true));
    checkpoints = [];
    statuses = ['ready'];
    thumbnail = null;
    container = null;
    thumbReply = () => json(200, {'success': true});
    containerReply = () => json(200, {'id': 'container'});
    api = FakePlatforms([
      ('POST', '/ig/media_publish', (_) => json(200, {'id': 'media1'})),
      (
        'POST',
        '/ig/media',
        (o) {
          container = o.data as Map<String, dynamic>? ?? o.queryParameters;
          return containerReply();
        },
      ),
      ('GET', '/container', (_) => json(200, {'status_code': 'FINISHED'})),
      ('GET', '/media1', (_) => json(200, {'permalink': 'https://www.instagram.com/reel/test/'})),
      ('POST', 'upload_phase=start', (_) => json(200, {'video_id': 'fb1'})),
      ('POST', 'rupload.facebook.com', (_) => json(200, {'success': true})),
      ('POST', 'upload_phase=finish', (_) => json(200, {'success': true})),
      ('POST', '/111/uploads', (_) => json(200, {'id': 'upload:s1'})),
      ('POST', 'upload:s1', (_) => json(200, {'h': 'handle'})),
      ('POST', '/page/videos', (_) => json(200, {'id': 'fb1'})),
      (
        'GET',
        '/fb1',
        (_) {
          checkpoints.add('status');
          return json(200, {
            'status': {'video_status': statuses.length > 1 ? statuses.removeAt(0) : statuses.single},
          });
        },
      ),
      (
        'POST',
        '/fb1/thumbnails',
        (o) {
          checkpoints.add('thumbnail');
          thumbnail = o.data as FormData;
          return thumbReply();
        },
      ),
    ]);
    client = MetaClient(
      http: Dio()..httpClientAdapter = api,
      webAuth: FakeWebAuth(),
      server: fakeServer([]),
      pollEvery: Duration.zero,
    );
  });

  Future<PublishOutcome> publish(SocialPlatform platform, {double seconds = 15, bool cover = true}) => client.publish(
    platform,
    account,
    PublishRequest(
      path: path,
      facts: VideoFacts(width: 1080, height: 1920, durationSec: seconds, bytes: 100),
      caption: 'A test Reel',
      coverUrl: cover && platform == SocialPlatform.instagram ? coverUrl : null,
      coverAtMs: 1200,
      coverBytes: cover ? jpeg : null,
      checkpoint: (kind, id) async => checkpoints.add('$kind/$id'),
    ),
    (_) {},
  );

  test('Instagram sends the temporary link only during creation and retains the resumable upload', () async {
    final outcome = await publish(SocialPlatform.instagram);
    expect(outcome.id, 'media1');
    expect(checkpoints, ['container/container', 'published/media1']);
    expect(container, containsPair('cover_url', coverUrl));
    expect(container, containsPair('upload_type', 'resumable'));
    expect(container, isNot(contains('thumb_offset')));
    expect(api.sent.any((s) => s.uri.queryParameters.containsKey('cover_url')), isFalse);
    expect(api.sent.singleWhere((s) => s.uri.host == 'rupload.facebook.com').bytes, 100);
  });

  test('Instagram keeps the selected frame when no hosted image is supplied', () async {
    await publish(SocialPlatform.instagram, cover: false);
    expect(container, containsPair('thumb_offset', '1200'));
    expect(container, isNot(contains('cover_url')));
  });

  test('Instagram hides temporary links in errors and does not silently recreate a Reel', () async {
    containerReply = () => json(400, {
      'error': {'message': 'could not fetch $coverUrl with page-secret'},
    });
    await expectLater(
      publish(SocialPlatform.instagram),
      throwsA(
        isA<InstagramContainerFailure>().having(
          (e) => e.message,
          'message',
          allOf(contains('cover'), isNot(contains('temporary')), isNot(contains('page-secret'))),
        ),
      ),
    );
    expect(api.sent, hasLength(1));
    expect(checkpoints, isEmpty);
  });

  test('Instagram reconnect failures are safe to retry before any video is sent', () async {
    containerReply = () => json(400, {
      'error': {'code': 190, 'message': 'Expired page-secret'},
    });
    await expectLater(
      publish(SocialPlatform.instagram),
      throwsA(isA<InstagramContainerFailure>().having((e) => e.needsReconnect, 'needsReconnect', isTrue)),
    );
    expect(api.sent, hasLength(1));
    expect(checkpoints, isEmpty);
  });

  for (final seconds in [15.0, 120.0]) {
    test('Facebook waits for processing and sends one preferred JPEG for a ${seconds}s video', () async {
      statuses = ['processing', 'ready'];
      final outcome = await publish(SocialPlatform.facebook, seconds: seconds);
      expect(outcome.id, 'fb1');
      expect(outcome.url, endsWith(seconds < 90 ? 'reel/fb1' : 'page/videos/fb1'));
      expect(outcome.coverWarning, isNull);
      expect(checkpoints, ['published/fb1', 'status', 'status', 'thumbnail']);
      final request = api.sent.last;
      expect(request.uri.path, endsWith('/fb1/thumbnails'));
      expect(request.headers['Authorization'], 'Bearer page-secret');
      expect(request.uri.toString(), isNot(contains('secret')));
      expect(Map.fromEntries(thumbnail!.fields), containsPair('is_preferred', 'true'));
      final file = thumbnail!.files.single;
      expect(file.key, 'source');
      expect(file.value.contentType.toString(), 'image/jpeg');
      expect(await file.value.clone().finalize().expand((chunk) => chunk).toList(), jpeg);
    });
  }

  test('Facebook with no cover skips thumbnail work', () async {
    await publish(SocialPlatform.facebook, cover: false);
    expect(checkpoints, ['published/fb1']);
  });

  test('Facebook cover rejection keeps the post and a retry sends only the JPEG', () async {
    thumbReply = () => json(400, {
      'error': {'code': 200, 'message': 'page-secret denied'},
    });
    final outcome = await publish(SocialPlatform.facebook);
    expect(outcome.confirmed, isTrue);
    expect(outcome.id, 'fb1');
    expect(outcome.coverWarning, contains('permissions'));
    expect(outcome.note, isNot(contains('secret')));
    expect(api.sent.where((s) => s.uri.queryParameters['upload_phase'] == 'finish'), hasLength(1));
    api.sent.clear();
    thumbReply = () => json(200, {'success': true});
    expect(await client.applyFacebookCover(account, outcome.id!, jpeg), isNull);
    expect(api.sent.map((s) => s.method), ['GET', 'POST']);
    expect(api.sent.last.uri.path, endsWith('/fb1/thumbnails'));
  });

  test('Facebook incomplete processing is bounded and a cover warning leaves the published ID intact', () async {
    statuses = ['processing'];
    final outcome = await publish(SocialPlatform.facebook);
    expect(outcome.id, 'fb1');
    expect(outcome.coverWarning, contains('processing'));
    expect(thumbnail, isNull);
    expect(checkpoints.length, lessThan(20));
  });

  test('Facebook must explicitly confirm thumbnail success', () async {
    thumbReply = () => json(200, {'success': false});
    final outcome = await publish(SocialPlatform.facebook);
    expect(outcome.confirmed, isTrue);
    expect(outcome.coverWarning, isNotNull);
    expect(outcome.url, endsWith('/reel/fb1'));
  });
}
