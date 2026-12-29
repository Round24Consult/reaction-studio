import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/meta_client.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/queue_catalog.dart';
import 'package:reaction_studio/core/social/queue_ticket.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';

import 'queue_cover_fixture.dart';
import 'social_test.dart' show FakePlatforms, FakeWebAuth, fakeServer, json;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const page = SocialAccount(
    service: SocialService.meta,
    name: 'My Page',
    data: {'pageId': 'page', 'pageToken': 'original', 'appId': '111', 'userToken': 'user'},
  );
  final other = page.copyWith(data: {'pageId': 'different', 'pageToken': 'wrong'});
  late SocialHub hub;
  late FakePlatforms api;
  late Directory dir;
  late File video;
  late File cover;
  late bool rejected;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SocialTokenStore();
    await store.save(page);
    await store.save(other);
    dir = await Directory.systemTemp.createTemp('facebook-cover-');
    addTearDown(() => dir.delete(recursive: true));
    video = File('${dir.path}/04 Ready to Post/012 - Guide/video.mp4');
    await video.create(recursive: true);
    await video.writeAsBytes([1, 2, 3]);
    cover = File('${video.parent.path}/video_cover.jpg');
    await cover.writeAsBytes(queueJpeg());
    rejected = true;
    api = FakePlatforms([
      ('POST', '/111/uploads', (_) => json(200, {'id': 'upload:s1'})),
      ('POST', 'upload:s1', (_) => json(200, {'h': 'handle'})),
      ('POST', '/page/videos', (_) => json(200, {'id': 'video1'})),
      (
        'GET',
        '/video1',
        (_) => json(200, {
          'status': {'video_status': 'ready'},
        }),
      ),
      ('POST', '/video1/thumbnails', (_) => rejected ? json(403, {}) : json(200, {'success': true})),
    ]);
    final server = fakeServer([]);
    hub = SocialHub(
      clients: {
        SocialService.meta: MetaClient(
          http: Dio()..httpClientAdapter = api,
          webAuth: FakeWebAuth(),
          server: server,
          pollEvery: Duration.zero,
        ),
      },
      store: store,
      server: server,
    );
  });

  Future<PublicationBatch> create({QueueTicket? ticket}) => PublicationBatch.create(
    dir.path,
    [const PublishDestination(account: page, platform: SocialPlatform.facebook)],
    (_) => PublishRequest(
      path: video.path,
      coverPath: cover.path,
      facts: const VideoFacts(width: 1920, height: 1080, durationSec: 120, bytes: 3),
      caption: 'Guide',
    ),
    ticket: ticket,
  );

  void expectCoverOnly() {
    expect(api.sent.map((r) => r.method), ['GET', 'POST']);
    expect(api.sent.first.uri.path, endsWith('/video1'));
    expect(api.sent.last.uri.path, endsWith('/video1/thumbnails'));
    expect(api.sent.every((r) => r.headers['Authorization'] == 'Bearer original'), isTrue);
  }

  test('a rejected Facebook thumbnail survives restart and retries only on the original Page video', () async {
    final batch = await create();
    await batch.run(hub, () {});
    expect(api.sent.where((r) => r.uri.path.endsWith('/page/videos')), hasLength(1));
    final saved = await PublicationBatch.load(batch.file);
    final d = saved.deliveries.single;
    expect(d.state, DeliveryState.published);
    expect(d.coverSent, isFalse);
    expect(d.canApplyCover, isTrue);
    expect(d.note, contains('permissions'));
    await video.delete();
    api.sent.clear();
    await saved.run(hub, () {});
    expect(api.sent, isEmpty);
    rejected = false;
    final retry = saved.applyCover(hub, d);
    await expectLater(saved.applyCover(hub, d), throwsA(isA<SocialException>()));
    await retry;
    expectCoverOnly();
    final result = (await PublicationBatch.load(batch.file)).deliveries.single;
    expect(result.state, DeliveryState.published);
    expect(result.remoteId, 'video1');
    expect(result.url, 'https://www.facebook.com/page/videos/video1');
    expect(result.note, isNull);
    expect(result.coverSent, isTrue);
  });

  test('a restart between the published checkpoint and the cover response cannot repost the video', () async {
    final batch = await create();
    String? checkpoint;
    await batch.run(hub, () {
      final d = batch.deliveries.single;
      if (d.state == DeliveryState.processing && d.hasCoverTarget) {
        checkpoint = batch.file.readAsStringSync();
      }
    });
    // Restore the actual on-disk snapshot from before the thumbnail request.
    await batch.file.writeAsString(checkpoint!);
    final saved = await PublicationBatch.load(batch.file);
    final d = saved.deliveries.single;
    expect(d.state, DeliveryState.published);
    expect(d.coverSent, isFalse);
    expect(d.remoteId, 'video1');
    api.sent.clear();
    await saved.run(hub, () {});
    expect(api.sent, isEmpty);
    rejected = false;
    await saved.applyCover(hub, d);
    expectCoverOnly();
    expect((await PublicationBatch.load(batch.file)).deliveries.single.coverSent, isTrue);
  });

  test('a disconnected Page cannot be substituted by another Page with the same display name', () async {
    final batch = await create();
    await batch.run(hub, () {});
    final saved = await PublicationBatch.load(batch.file);
    await hub.store.removeConnection(page.connectionId);
    api.sent.clear();
    await expectLater(saved.applyCover(hub, saved.deliveries.single), throwsA(isA<SocialException>()));
    expect(saved.running, isFalse);
    expect(api.sent, isEmpty);
    final d = (await PublicationBatch.load(batch.file)).deliveries.single;
    expect(d.connectionId, page.connectionId);
    expect(d.state, DeliveryState.published);
    expect(d.coverSent, isFalse);
  });

  test('legacy Facebook history with a shared export path cannot submit an unreviewed image', () async {
    final batch = await create();
    final data = batch.deliveries.single.toJson()
      ..['state'] = 'published'
      ..['remoteKind'] = 'published'
      ..['remoteId'] = 'video1'
      ..remove('coverSent');
    (data['request'] as Map).remove('customCover');
    final d = Delivery.fromJson(data);
    batch.deliveries[0] = d;
    expect(d.canApplyCover, isFalse);
    await expectLater(batch.applyCover(hub, d), throwsA(isA<SocialException>()));
    expect(api.sent, isEmpty);
  });

  test('a queued retry checks the archived JPEG against the reviewed image', () async {
    final ticket = QueueTicket(
      video: ReadyVideo(
        number: '012',
        sourceId: 'guide',
        sha256: sha256.convert(await video.readAsBytes()).toString(),
        coverSha256: sha256.convert(queueJpeg()).toString(),
        path: video.path,
        title: 'Guide',
        description: '',
        url: '',
        published: false,
        links: const {},
      ),
      at: DateTime.now(),
      scheduled: false,
      archive: true,
    );
    final batch = await create(ticket: ticket);
    await batch.run(hub, () {});
    ticket.stage = QueueStage.done;
    await batch.save();
    final archived = File('${File(ticket.videoPath).parent.path}/video_cover.jpg');
    await archived.parent.create(recursive: true);
    await archived.writeAsBytes(queueJpeg()..[10] ^= 1);
    // The original still exists, so using its path would bypass this check.
    final saved = await PublicationBatch.load(batch.file);
    final d = saved.deliveries.single;
    api.sent.clear();
    rejected = false;
    await expectLater(saved.applyCover(hub, d), throwsA(isA<SocialException>()));
    expect(api.sent, isEmpty);
    expect(d.coverSent, isFalse);
    await archived.writeAsBytes(queueJpeg());
    await saved.applyCover(hub, d);
    expectCoverOnly();
    expect((await PublicationBatch.load(batch.file)).deliveries.single.coverSent, isTrue);
  });
}
