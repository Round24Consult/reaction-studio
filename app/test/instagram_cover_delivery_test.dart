import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/services/download_api.dart';
import 'package:reaction_studio/core/social/meta_client.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';

import 'queue_cover_fixture.dart';
import 'social_test.dart' show FakePlatforms, FakeWebAuth, json, videoFile;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = SocialAccount(
    service: SocialService.meta,
    name: 'Page',
    data: {'pageId': 'page', 'igId': 'ig', 'pageToken': 'page-key'},
  );
  const id = '0123456789abcdef0123456789abcdef';
  const origin = 'https://server.example.org';
  const url = '$origin/v1/social/covers/$id.jpg';
  final jpeg = queueJpeg();
  late DownloadApi server;
  late FakePlatforms host, meta;
  late PublicationBatch batch;
  late SocialHub hub;
  late RequestOptions container;
  late ResponseBody Function() stage;
  late String processing;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final (path, bytes) = await videoFile(340);
    final dir = File(path).parent;
    addTearDown(() => dir.delete(recursive: true));
    final cover = await File('${dir.path}/video_cover.jpg').writeAsBytes(jpeg);
    processing = 'FINISHED';
    stage = () => json(201, {'id': id});
    host = FakePlatforms([
      ('GET', '/v1/social/config', (_) => json(200, {'redirect_uri': '$origin/oauth/callback'})),
      ('POST', '/v1/social/covers', (_) => stage()),
      ('DELETE', '/v1/social/covers/$id', (_) => ResponseBody.fromString('', 204)),
    ]);
    meta = FakePlatforms([
      ('POST', '/ig/media_publish', (_) => json(200, {'id': 'posted'})),
      (
        'POST',
        '/ig/media',
        (o) {
          container = o;
          return json(200, {'id': 'container'});
        },
      ),
      ('POST', 'rupload.facebook.com', (_) => json(200, {'success': true})),
      ('GET', '/container', (_) => json(200, {'status_code': processing})),
      ('GET', '/posted', (_) => json(200, {'permalink': 'https://www.instagram.com/reel/test/'})),
    ]);
    server = DownloadApi(baseUrl: origin, token: 'server-key', dio: Dio()..httpClientAdapter = host);
    final store = SocialTokenStore();
    await store.save(account);
    hub = SocialHub(
      clients: {
        SocialService.meta: MetaClient(
          http: Dio()..httpClientAdapter = meta,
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
        facts: VideoFacts(width: 1080, height: 1920, durationSec: 15, bytes: bytes),
        caption: 'Demo',
        coverAtMs: 250,
        coverPath: cover.path,
      ),
    );
  });

  test('only the JPEG reaches the host, Instagram receives the link and the app revokes it', () async {
    batch = await PublicationBatch.load(batch.file);
    await batch.run(hub, () {});
    final d = batch.deliveries.single;
    expect(d.state, DeliveryState.published);
    expect(d.coverSent, isTrue);
    final sent = host.sent.singleWhere((s) => s.method == 'POST');
    expect(sent.bytes, jpeg.length);
    expect(sent.headers['Authorization'], 'Bearer server-key');
    expect(sent.headers[Headers.contentTypeHeader], 'image/jpeg');
    expect(container.data['cover_url'], url);
    expect(container.data.containsKey('thumb_offset'), isFalse);
    expect(meta.sent.any((s) => s.headers.toString().contains('server-key')), isFalse);
    expect(host.sent.last.method, 'DELETE');
    expect(host.sent.last.uri.path, '/v1/social/covers/$id');
    final saved = await batch.file.readAsString();
    for (final value in [id, base64Encode(jpeg), 'page-key', 'server-key']) {
      expect(saved, isNot(contains(value)));
    }
    expect(d.canApplyCover, isFalse);
  });

  test('hosting failure keeps the selected frame and never duplicates the Reel', () async {
    stage = () => json(503, {'detail': 'private server internals'});
    await batch.run(hub, () {});
    batch = await PublicationBatch.load(batch.file);
    await batch.run(hub, () {});
    expect(container.queryParameters['thumb_offset'], '250');
    expect(container.queryParameters.containsKey('cover_url'), isFalse);
    final d = batch.deliveries.single;
    expect(d.state, DeliveryState.published);
    expect(d.note, contains('video frame'));
    expect(d.coverSent, isFalse);
    expect(d.note, isNot(contains('private server internals')));
    expect(meta.sent.where((s) => s.uri.path.endsWith('/media_publish')), hasLength(1));
  });

  test('resume uses the same container without rehosting or requiring the local cover', () async {
    processing = 'IN_PROGRESS';
    await batch.run(hub, () {});
    batch = await PublicationBatch.load(batch.file);
    final d = batch.deliveries.single;
    expect(d.state, DeliveryState.unknown);
    expect(host.sent.any((s) => s.method == 'DELETE'), isFalse);
    await File(d.request.coverPath!).delete();
    processing = 'FINISHED';
    await batch.reconcile(hub, d);
    await batch.finishInstagram(hub, d);
    expect(host.sent.where((s) => s.method == 'POST'), hasLength(1));
    expect(meta.sent.where((s) => s.uri.path.endsWith('/media')), hasLength(1));
    expect(d.state, DeliveryState.published);
    expect(d.coverSent, isTrue);
  });

  test('old shared export paths do not silently opt in to Instagram hosting', () async {
    final row = batch.deliveries.single.toJson();
    (row['request'] as Map).remove('customCover');
    batch.deliveries[0] = Delivery.fromJson(row);
    await batch.run(hub, () {});
    expect(host.sent.where((s) => s.method == 'POST'), isEmpty);
    expect(container.queryParameters['thumb_offset'], '250');
    expect(batch.deliveries.single.coverSent, isNull);
  });

  test('no cover sent to plaintext hosts and no untrusted URL from the server', () async {
    for (final address in ['http://example.org', 'https://user:secret@example.org', 'https://localhost']) {
      final api = DownloadApi(baseUrl: address, token: 'key', dio: Dio()..httpClientAdapter = host);
      await expectLater(api.stageCover(jpeg), throwsA(isA<DownloadApiException>()));
    }
    expect(host.sent, isEmpty);
    stage = () => json(201, {'id': '../other'});
    await expectLater(server.stageCover(jpeg), throwsA(isA<DownloadApiException>()));
    await expectLater(server.removeCover('https://other.example/$id.jpg'), throwsA(isA<DownloadApiException>()));
    expect(host.sent, hasLength(1));
  });
}
