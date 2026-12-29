import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/publishing_queue.dart';
import 'package:reaction_studio/core/social/queue_catalog.dart';
import 'package:reaction_studio/core/social/queue_ticket.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/social/youtube_client.dart';

import 'queue_cover_fixture.dart';
import 'social_test.dart' show FakePlatforms, FakeWebAuth, fakeServer, json;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory workspace, package;
  late QueueCatalog catalog;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('queue test ');
    final root = '${workspace.path}/04 Ready to Post';
    const name = '006 - A video';
    package = await Directory('$root/$name').create(recursive: true);
    catalog = QueueCatalog(root);
    const fields =
        'video_number,topic,workflow,status,title,url,description,'
        'youtube_url,instagram_url,facebook_url,x_url,tiktok_status,project,'
        'video_file,captions_file,source_url,source_id,video_sha256,'
        'other_sha256,visual_ids';
    final meta = <String, Object>{
      for (final key in fields.split(',')) key: '',
      'video_number': 6,
      'source_id': 'test-source',
      'title': 'A video',
      'description': 'A demo 🛠',
      'status': 'final',
      'video_file': '$name/video.mp4',
      'captions_file': '$name/captions.srt',
      'video_sha256': sha256.convert(utf8.encode('mp4')).toString(),
      'captions_sha256': sha256.convert(utf8.encode('srt')).toString(),
    };
    Future<void> save(String key, String value) =>
        File('${package.path}/$key').writeAsString(value);
    await save('metadata.json', jsonEncode(meta));
    await save('video.mp4', 'mp4');
    await save('captions.srt', 'srt');
    await save('title.txt', 'A video\n');
    await save('description.txt', 'A demo 🛠\n');
    final line = fields
        .split(',')
        .map((k) => k == 'video_number' ? '006' : meta[k])
        .join(',');
    await File('${workspace.path}/videos.csv')
        .writeAsString('\ufeff$fields\r\n$line\r\n');
  });

  tearDown(() => workspace.delete(recursive: true));

  test('platform copy survives catalog, save, verify and archive', () async {
    final file = File('${package.path}/metadata.json');
    final meta = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final captions = {
      for (final p in SocialPlatform.values) p.name: 'A ${p.name} tip #Design',
    };
    meta['platform_copy'] = captions;
    await file.writeAsString(jsonEncode(meta));
    final item = (await catalog.scan()).single;
    expect(item.platformCopy[SocialPlatform.youtube], 'A youtube tip #Design');
    final saved = ReadyVideo.fromJson(jsonDecode(jsonEncode(item)));
    expect((await catalog.verify(saved)).platformCopy, item.platformCopy);
    captions['instagram'] = 'Changed after review';
    await file.writeAsString(jsonEncode(meta));
    await expectLater(catalog.verify(saved), throwsA(isA<SocialException>()));
    final current = (await catalog.scan()).single;
    await catalog.record(current, {}, complete: true, archive: true);
    final archive = File(
      '${workspace.path}/05 Archive/Published/006 - A video/metadata.json',
    );
    expect(jsonDecode(await archive.readAsString())['platform_copy'], captions);
  });

  test(
    'discovers, verifies and refreshes only the local JPEG sidecar',
    () async {
      final file = File('${package.path}/video_cover.jpg');
      expect((await catalog.scan()).single.coverPath, isNull);
      final jpeg = queueJpeg();
      await file.writeAsBytes(jpeg);
      final video = (await catalog.scan()).single;
      expect(video.coverPath, await file.resolveSymbolicLinks());
      expect(video.coverSha256, sha256.convert(jpeg).toString());
      expect(await video.readCover(), jpeg);
      final frozen = ReadyVideo.fromJson(jsonDecode(jsonEncode(video)));
      expect((await catalog.verify(frozen)).coverSha256, video.coverSha256);
      // Change a byte in the JPEG comment, leaving it a decodable image.
      jpeg[25] ^= 1;
      await file.writeAsBytes(jpeg);
      expect(await frozen.readCover(), isNull);
      expect(
        (await catalog.scan()).single.coverSha256,
        sha256.convert(jpeg).toString(),
      );
      await file.delete();
      expect((await catalog.scan()).single.coverInvalid, isFalse);
      expect(await frozen.readCover(), isNull);
    },
  );

  test(
    'unusable and linked covers fall back without breaking the list',
    () async {
      final file = File('${package.path}/video_cover.jpg');
      for (final data in [
        <int>[],
        [255, 216, 255, 217],
        List.filled(2000001, 0),
      ]) {
        await file.writeAsBytes(data);
        final v = (await catalog.scan()).single;
        expect(v.coverInvalid, isTrue);
        expect(v.coverPath, isNull);
      }
      await file.delete();
      final external = await File('${workspace.path}/other.jpg')
          .writeAsBytes(queueJpeg());
      await Link(file.path).create(external.path);
      final video = (await catalog.scan()).single;
      expect(video.coverInvalid, isTrue);
      expect(video.coverPath, isNull);
      expect(await video.readCover(), isNull);
    },
  );

  test(
    'only the reviewed image can upload and an archived retry sends no MP4',
    () async {
      const account = SocialAccount(
        service: SocialService.youtube,
        name: 'Test',
        data: {'channelId': 'test', 'accessToken': 'fake'},
      );
      FlutterSecureStorage.setMockInitialValues({});
      final store = SocialTokenStore();
      await store.save(account);
      var rejected = true;
      final api = FakePlatforms([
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
        ('PUT', '/session', (_) => json(200, {'id': 'clip001'})),
        (
          'GET',
          '/youtube/v3/videos',
          (_) => json(200, {
            'items': [
              {
                'processingDetails': {'processingStatus': 'succeeded'},
              },
            ],
          }),
        ),
        ('POST', '/thumbnails/set', (_) => json(rejected ? 403 : 200, {})),
      ]);
      final server = fakeServer([]);
      final hub = SocialHub(
        clients: {
          SocialService.youtube: YouTubeClient(
            http: Dio()..httpClientAdapter = api,
            webAuth: FakeWebAuth(),
            server: server,
          ),
        },
        store: store,
        server: server,
      );
      final queue = PublishingQueue(
        documents: workspace.path,
        catalog: catalog,
        hub: () => hub,
        enabled: (_) => true,
        probe: (_) async => const VideoFacts(
          width: 720,
          height: 1280,
          durationSec: 12,
          bytes: 3,
        ),
      );
      addTearDown(queue.dispose);
      final cover = File('${package.path}/video_cover.jpg');
      await cover.writeAsBytes(queueJpeg());
      await queue.refresh();
      Future<void> submit() => queue.enqueue(
        videos: queue.videos,
        destinations: const [
          PublishDestination(
            account: account,
            platform: SocialPlatform.youtube,
          ),
        ],
        captions: {},
        titles: {},
        privacy: 'unlisted',
        times: [],
        archive: true,
      );
      await cover.delete();
      await expectLater(submit(), throwsStateError);
      expect(queue.jobs, isEmpty);
      await cover.writeAsBytes(queueJpeg());
      await submit();
      final id = queue.jobs.single.id;
      await cover.delete();
      await queue.tick();
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
      expect(queue.jobs.single.ticket!.problem, contains('cover'));
      expect(api.sent, isEmpty);
      await cover.writeAsBytes(queueJpeg());
      await queue.retry(id);
      final job = queue.jobs.single;
      expect(job.ticket!.complete, isTrue);
      expect(job.deliveries.single.coverSent, isFalse);
      expect(await cover.exists(), isFalse);
      expect(api.sent.last.uri.path, endsWith('/thumbnails/set'));
      expect(api.sent.last.bytes, queueJpeg().length);
      final dest = job.deliveries.single.destinationId;
      final archived = File(
        '${File(job.ticket!.videoPath).parent.path}/video_cover.jpg',
      );
      await archived.writeAsString('different cover');
      await expectLater(
        queue.retryCover(id, dest),
        throwsA(isA<SocialException>()),
      );
      await archived.writeAsBytes(queueJpeg());
      rejected = false;
      await queue.retryCover(id, dest);
      expect(queue.jobs.single.deliveries.single.coverSent, isTrue);
      expect(api.sent.last.uri.queryParameters['videoId'], 'clip001');
      expect(api.sent.map((s) => s.method), [
        'POST',
        'PUT',
        'GET',
        'POST',
        'GET',
        'POST',
      ]);
      expect(api.sent.last.bytes, queueJpeg().length);
      await expectLater(queue.retryCover(id, dest), throwsStateError);
    },
  );

  test('bundled catalog retains new links and archives once', () async {
    final video = (await catalog.scan()).single;
    expect(video.number, '006');
    expect(video.description, 'A demo 🛠');
    expect(video.published, isFalse);
    expect(video.links, isEmpty);
    final frozen = ReadyVideo.fromJson(jsonDecode(jsonEncode(video)));
    expect(frozen.toJson(), video.toJson());
    const links = {
      SocialPlatform.instagram: 'https://www.instagram.com/reel/abc/',
    };
    await catalog.record(frozen, links, complete: false, archive: false);
    final fresh = await catalog.verify(frozen);
    expect(fresh.links, links);
    expect(fresh.published, isFalse);
    await catalog.record(frozen, {}, complete: true, archive: false);
    expect((await catalog.scan()).single.published, isTrue);
    for (var retry = 0; retry < 2; retry++) {
      await catalog.record(frozen, links, complete: true, archive: true);
    }
    expect(await catalog.scan(), isEmpty);
    expect(
      await File(
        '${workspace.path}/05 Archive/Published/006 - A video/video.mp4',
      ).readAsString(),
      'mp4',
    );
  });

  test('changed video is blocked before upload or link updates', () async {
    final video = (await catalog.scan()).single;
    await File(video.path).writeAsString('modified');
    final mismatch = throwsA(
      isA<SocialException>().having(
        (e) => e.message,
        'error',
        contains('SHA-256'),
      ),
    );
    await expectLater(catalog.verify(video), mismatch);
    await expectLater(
      catalog.record(video, {}, complete: true, archive: true),
      mismatch,
    );
    expect(await package.exists(), isTrue);
  });
}
