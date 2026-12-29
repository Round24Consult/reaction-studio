import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:dio/dio.dart';
import 'package:reaction_studio/core/services/download_api.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_config.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';

class TestClient extends SocialClient {
  TestClient()
    : super(
        http: Dio(),
        webAuth: const WebAuth(),
        server: DownloadApi(baseUrl: 'http://localhost', token: ''),
      );
  int active = 0, maximum = 0;
  final List<String> sent = [];
  String? fail;
  @override
  SocialService get service => SocialService.youtube;
  @override
  Future<SocialAccount> connect(
    SocialConfig config, {
    ChoosePage? choosePage,
  }) => throw UnimplementedError();
  @override
  Future<PublishOutcome> publish(
    SocialPlatform platform,
    SocialAccount account,
    PublishRequest request,
    void Function(double) progress,
  ) async {
    sent.add(account.name);
    active++;
    if (active > maximum) maximum = active;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 15));
      if (account.name == fail) throw const SocketException('Connection lost');
      await request.checkpoint?.call('published', account.name);
      return PublishOutcome(
        id: account.name,
        url: 'https://example.com/${account.name}',
      );
    } finally {
      active--;
    }
  }
}

class TestHub extends SocialHub {
  TestHub(TestClient client, SocialTokenStore store)
    : super(
        clients: {SocialService.youtube: client},
        store: store,
        server: DownloadApi(baseUrl: 'http://localhost', token: ''),
      );
  @override
  Future<SocialAccount> fresh(SocialAccount account) async => account;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test('legacy migration preserves accounts; same platform has independent destinations', () async {
    const secure = FlutterSecureStorage();
    await secure.write(
      key: 'social.youtube',
      value: '{"service":"youtube","name":"old","data":{"channelId":"old","accessToken":"private"}}',
    );
    final store = SocialTokenStore();
    expect((await store.connections()).single.name, 'old');
    await store.save(
      const SocialAccount(
        service: SocialService.youtube,
        name: 'new',
        data: {'channelId': 'new'},
      ),
    );
    expect((await store.connections()).length, 2);
    await store.removeConnection('youtube:new');
    expect((await store.connections()).single.name, 'old');
    expect((await store.readAll())[SocialService.youtube]!.name, 'old');
  });
  test(
    'two workers; success not retried and interrupted submission stays unknown',
    () async {
      final temp = await Directory.systemTemp.createTemp('publication-test-');
      try {
        final media = File('${temp.path}/video.mp4');
        await media.writeAsBytes([1, 2, 3]);
        final store = SocialTokenStore();
        final destinations = <PublishDestination>[];
        for (final id in ['a', 'b', 'c']) {
          final a = SocialAccount(
            service: SocialService.youtube,
            name: id,
            data: {'channelId': id},
          );
          await store.save(a);
          destinations.add(
            PublishDestination(account: a, platform: SocialPlatform.youtube),
          );
        }
        final batch = await PublicationBatch.create(
          temp.path,
          destinations,
          (_) => PublishRequest(
            path: media.path,
            facts: const VideoFacts(
              width: 1080,
              height: 1920,
              durationSec: 10,
              bytes: 3,
            ),
            caption: 'hello',
          ),
        );
        final client = TestClient()..fail = 'b';
        final hub = TestHub(client, store);
        await batch.run(hub, () {});
        expect(client.maximum, 2);
        expect(batch.deliveries.map((d) => d.state), [
          DeliveryState.published,
          DeliveryState.unknown,
          DeliveryState.published,
        ]);
        final restored = await PublicationBatch.load(batch.file);
        await restored.run(hub, () {});
        expect(client.sent, unorderedEquals(['a', 'b', 'c']));
        expect(await batch.file.readAsString(), isNot(contains('accessToken')));
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );
  test(
    'restart recovers final checkpoint and marks active submission unknown',
    () {
      final d = Delivery(
        destinationId: 'x',
        connectionId: 'a',
        platform: SocialPlatform.youtube,
        label: 'A',
        request: const PublishRequest(
          path: 'v.mp4',
          facts: VideoFacts(width: 1, height: 1, durationSec: 2, bytes: 3),
          caption: '',
        ),
        state: DeliveryState.uploading,
      );
      expect(Delivery.fromJson(d.toJson()).state, DeliveryState.unknown);
      d.remoteKind = 'published';
      d.remoteId = 'remote';
      expect(Delivery.fromJson(d.toJson()).state, DeliveryState.published);
    },
  );
}
