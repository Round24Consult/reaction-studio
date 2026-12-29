import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/meta_client.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';

import 'social_test.dart' show FakePlatforms, FakeWebAuth, fakeServer, json, videoFile;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = SocialAccount(
    service: SocialService.meta,
    name: 'Page',
    data: {'pageId': 'page', 'igId': 'ig', 'pageToken': 'token', 'appId': '111'},
  );
  const refusal = 'The ig container is not in the status to upload a video';
  late FakePlatforms api;
  late SocialHub hub;
  late PublicationBatch batch;
  late Delivery reel;
  late List<String> statuses;
  late ResponseBody Function() upload;
  late ResponseBody Function() publish;
  late ResponseBody Function() permalink;
  int posts(String suffix) => api.sent.where((s) => s.method == 'POST' && s.uri.path.endsWith(suffix)).length;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final (path, bytes) = await videoFile(450);
    final dir = File(path).parent;
    addTearDown(() => dir.delete(recursive: true));
    statuses = ['FINISHED'];
    upload = () => json(400, {
      'debug_info': {
        'type': 'ProcessingFailedError',
        'message': jsonEncode({
          'success': false,
          'error': {'message': refusal},
        }),
      },
    });
    publish = () => json(200, {'id': 'media1'});
    permalink = () => json(200, {'permalink': 'https://www.instagram.com/reel/test/'});
    api = FakePlatforms([
      ('POST', '/ig/media_publish', (_) => publish()),
      ('POST', '/ig/media', (_) => json(200, {'id': 'container1'})),
      ('POST', 'rupload.facebook.com', (_) => upload()),
      (
        'GET',
        '/container1',
        (_) => json(200, {'status_code': statuses.length > 1 ? statuses.removeAt(0) : statuses.single}),
      ),
      ('GET', '/media1', (_) => permalink()),
    ]);
    final server = fakeServer([]);
    final store = SocialTokenStore();
    await store.save(account);
    hub = SocialHub(
      clients: {
        SocialService.meta: MetaClient(
          http: Dio()..httpClientAdapter = api,
          webAuth: FakeWebAuth(),
          server: server,
          pollEvery: Duration.zero,
          retryPause: Duration.zero,
        ),
      },
      store: store,
      server: server,
    );
    batch = await PublicationBatch.create(
      dir.path,
      [const PublishDestination(account: account, platform: SocialPlatform.instagram)],
      (_) => PublishRequest(
        path: path,
        facts: VideoFacts(width: 1080, height: 1920, durationSec: 50, bytes: bytes),
        caption: 'Test',
      ),
    );
    reel = batch.deliveries.single;
  });

  Future<void> restoreInterrupted() async {
    reel
      ..state = DeliveryState.unknown
      ..remoteKind = 'container'
      ..remoteId = 'container1'
      ..error = refusal;
    await batch.save();
    batch = await PublicationBatch.load(batch.file);
    reel = batch.deliveries.single;
  }

  test('nested refusal checks processing and finishes the first upload once', () async {
    statuses = ['IN_PROGRESS', 'FINISHED'];
    await batch.run(hub, () {});
    expect(reel.state, DeliveryState.published);
    expect(reel.remoteId, 'media1');
    expect(reel.url, endsWith('/reel/test/'));
    expect(posts('/container1'), 1);
    expect(posts('/ig/media_publish'), 1);
    expect(api.sent.where((s) => s.method == 'GET' && s.uri.path.endsWith('/container1')), hasLength(2));
  });

  test('success false in a 200 response checks the container and never republishes', () async {
    upload = () => json(200, {
      'success': false,
      'error': {'message': refusal},
    });
    statuses = ['PUBLISHED'];
    await batch.run(hub, () {});
    expect(posts('/container1'), 1);
    expect(posts('/ig/media_publish'), 0);
    expect(reel.state, DeliveryState.published);
    expect(reel.remoteKind, 'container-published');
    expect(reel.url, isNull);
    reel.state = DeliveryState.processing;
    expect(Delivery.fromJson(reel.toJson()).state, DeliveryState.published);
  });

  test('a 5xx after upload and lost publish response recover without sending twice', () async {
    upload = () => json(504, {});
    publish = () => json(502, {});
    statuses = ['FINISHED', 'PUBLISHED'];
    await batch.run(hub, () {});
    expect(posts('/container1'), 1);
    expect(posts('/ig/media_publish'), 1);
    expect(reel.state, DeliveryState.published);
    expect(reel.remoteKind, 'container-published');
  });

  test('permalink failure leaves a durable published media ID', () async {
    permalink = () => json(500, {});
    await batch.run(hub, () {});
    expect(reel.state, DeliveryState.published);
    expect(reel.error, isNull);
    expect(reel.remoteId, 'media1');
    expect(reel.remoteKind, 'published');
  });

  test('history GET is read-only and approval finishes this upload without a local file', () async {
    await restoreInterrupted();
    await File(reel.request.path).delete();
    final other = Delivery(
      destinationId: 'other',
      connectionId: account.connectionId,
      platform: SocialPlatform.facebook,
      label: 'Facebook',
      request: reel.request,
      state: DeliveryState.failed,
      error: 'Unrelated',
    );
    batch.deliveries.add(other);
    await expectLater(batch.finishInstagram(hub, reel), throwsA(isA<SocialException>()));
    await batch.reconcile(hub, reel);
    expect(reel.instagramReady, isTrue);
    expect(reel.error, isNull);
    expect(api.sent.map((r) => r.method), ['GET']);
    expect((await PublicationBatch.load(batch.file)).deliveries.first.instagramReady, isFalse);
    final finishing = batch.finishInstagram(hub, reel);
    await expectLater(batch.finishInstagram(hub, reel), throwsA(isA<SocialException>()));
    await finishing;
    expect(api.sent.map((r) => r.method), ['GET', 'GET', 'POST', 'GET']);
    expect(api.sent.singleWhere((r) => r.method == 'POST').uri.queryParameters['creation_id'], 'container1');
    expect(reel.state, DeliveryState.published);
    expect(other.state, DeliveryState.failed);
    expect(other.error, 'Unrelated');
    expect((await PublicationBatch.load(batch.file)).deliveries.first.remoteId, 'media1');
  });

  test('an already published Reel between check and consent is never resubmitted', () async {
    await restoreInterrupted();
    statuses = ['FINISHED', 'PUBLISHED'];
    await batch.reconcile(hub, reel);
    await batch.finishInstagram(hub, reel);
    expect(api.sent.every((s) => s.method == 'GET'), isTrue);
    expect(reel.state, DeliveryState.published);
    expect(reel.remoteKind, 'container-published');
  });

  for (final status in ['ERROR', 'EXPIRED', 'IN_PROGRESS', 'PUBLISHED']) {
    test('a saved $status container is not submitted by a status check', () async {
      await restoreInterrupted();
      statuses = [status];
      await batch.reconcile(hub, reel);
      expect(reel.instagramReady, isFalse);
      expect(reel.state, switch (status) {
        'PUBLISHED' => DeliveryState.published,
        'IN_PROGRESS' => DeliveryState.unknown,
        _ => DeliveryState.failed,
      });
      await expectLater(batch.finishInstagram(hub, reel), throwsA(isA<SocialException>()));
      expect(api.sent.map((s) => s.method), ['GET']);
    });
  }
  test('processing timeout leaves the original ID available for later checks', () async {
    statuses = ['IN_PROGRESS'];
    await batch.run(hub, () {});
    await batch.run(hub, () {});
    expect(reel.hasInstagramContainer, isTrue);
    expect(reel.state, DeliveryState.unknown);
    expect(posts('/container1'), 1);
    expect(posts('/ig/media_publish'), 0);
    expect(api.sent.where((s) => s.method == 'GET'), hasLength(6));
  });
}
