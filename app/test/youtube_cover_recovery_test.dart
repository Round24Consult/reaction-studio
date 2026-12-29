import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/social/youtube_client.dart';

import 'social_test.dart' show FakePlatforms, FakeWebAuth, fakeServer, json;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = SocialAccount(
    service: SocialService.youtube,
    name: 'My channel',
    data: {'channelId': 'channel1', 'accessToken': 'original'},
  );
  late SocialHub hub;
  late FakePlatforms api;
  late PublicationBatch batch;
  late File video;
  late String processing;
  late bool rejected;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SocialTokenStore();
    await store.save(channel);
    final dir = await Directory.systemTemp.createTemp('youtube-cover-');
    addTearDown(() => dir.delete(recursive: true));
    video = File('${dir.path}/short.mp4');
    await video.writeAsBytes([1, 2, 3]);
    final cover = File('${dir.path}/short_cover.jpg');
    await cover.writeAsBytes([255, 216, 255, 217]);
    batch = await PublicationBatch.create(
      dir.path,
      [
        const PublishDestination(
          account: channel,
          platform: SocialPlatform.youtube,
        ),
      ],
      (_) => PublishRequest(
        path: video.path,
        coverPath: cover.path,
        facts: const VideoFacts(
          width: 1080,
          height: 1920,
          durationSec: 42,
          bytes: 3,
        ),
        title: 'My Short',
        caption: 'Example',
        youtubePrivacy: 'unlisted',
      ),
    );
    processing = 'processing';
    rejected = false;
    api = FakePlatforms([
      (
        'POST',
        '/upload/youtube/v3/videos',
        (_) => json(
          200,
          {},
          headers: {
            'location': ['https://example.org/session'],
          },
        ),
      ),
      ('PUT', '/session', (_) => json(200, {'id': 'video1'})),
      (
        'GET',
        '/youtube/v3/videos',
        (_) => json(200, {
          'items': [
            {
              'id': 'video1',
              'processingDetails': {'processingStatus': processing},
            },
          ],
        }),
      ),
      (
        'POST',
        '/thumbnails/set',
        (_) => rejected ? json(403, {}) : json(200, {}),
      ),
    ]);
    final server = fakeServer([]);
    hub = SocialHub(
      clients: {
        SocialService.youtube: YouTubeClient(
          http: Dio()..httpClientAdapter = api,
          webAuth: FakeWebAuth(),
          server: server,
          waitAtMost: Duration.zero,
        ),
      },
      store: store,
      server: server,
    );
  });

  test('slow processing preserves the post, then retry sends only the chosen cover', () async {
    var preparing = false;
    await batch.run(hub, () {
      final d = batch.deliveries.single;
      if (d.hasYouTubeCover && d.state == DeliveryState.processing) {
        preparing = true;
      }
    });
    expect(preparing, isTrue);
    expect(api.sent.map((s) => s.method), ['POST', 'PUT', 'GET']);
    await video.delete();
    final saved = await PublicationBatch.load(batch.file);
    final d = saved.deliveries.single;
    expect(d.state, DeliveryState.published);
    expect(d.coverSent, isFalse);
    expect(d.note, contains('processing'));
    expect(d.canApplyCover, isTrue);
    await saved.run(hub, () {});
    expect(api.sent.length, 3);
    processing = 'succeeded';
    await saved.applyYouTubeCover(hub, d);
    final result = (await PublicationBatch.load(batch.file)).deliveries.single;
    expect(result.coverSent, isTrue);
    expect(result.state, DeliveryState.published);
    expect(result.remoteId, 'video1');
    expect(result.url, 'https://youtube.com/shorts/video1');
    expect(result.note, 'Uploaded as unlisted.');
    expect(api.sent.map((s) => s.method), [
      'POST',
      'PUT',
      'GET',
      'GET',
      'POST',
    ]);
    expect(api.sent.last.uri.path, endsWith('/thumbnails/set'));
    expect(api.sent.last.uri.queryParameters['videoId'], 'video1');
    expect(api.sent.last.bytes, 4);
  });

  test('an old post with no cover status can retry after an interruption or rejection', () async {
    final d = batch.deliveries.single
      ..state = DeliveryState.processing
      ..remoteKind = 'published'
      ..remoteId = 'existing';
    final old = Delivery.fromJson(d.toJson()..remove('coverSent'));
    expect(old.canApplyCover, isTrue);
    batch.deliveries[0] = old;
    processing = 'succeeded';
    rejected = true;
    await batch.applyYouTubeCover(hub, old);
    expect(old.state, DeliveryState.published);
    expect(old.coverSent, isFalse);
    expect(old.note, contains('declined'));
    rejected = false;
    await batch.applyYouTubeCover(hub, old);
    expect(old.coverSent, isTrue);
    expect(old.note, isNot(contains('declined')));
    expect(api.sent.where((s) => s.method == 'PUT'), isEmpty);
    expect(api.sent.last.uri.queryParameters['videoId'], 'existing');
  });

  test('thumbnail recovery rejects wrong batch, unpublished video and disconnected channel', () async {
    final d = batch.deliveries.single;
    await expectLater(
      batch.applyYouTubeCover(hub, d),
      throwsA(isA<SocialException>()),
    );
    d
      ..state = DeliveryState.published
      ..remoteKind = 'published'
      ..remoteId = 'existing';
    await expectLater(
      batch.applyYouTubeCover(hub, Delivery.fromJson(d.toJson())),
      throwsA(isA<SocialException>()),
    );
    await hub.store.removeConnection(channel.connectionId);
    await hub.store.save(channel.copyWith(data: {'channelId': 'other'}));
    await expectLater(
      batch.applyYouTubeCover(hub, d),
      throwsA(isA<SocialException>()),
    );
    expect(api.sent, isEmpty);
    expect(batch.running, isFalse);
    expect(d.state, DeliveryState.published);
  });
}
