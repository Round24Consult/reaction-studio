import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/social/youtube_client.dart';

import 'social_test.dart' show FakePlatforms, FakeWebAuth, Reply, fakeServer, json, videoFile;

void main() {
  const account = SocialAccount(service: SocialService.youtube, name: 'Channel', data: {'accessToken': 'test'});

  ResponseBody processing(String status) => json(200, {
    'items': [
      {
        'processingDetails': {'processingStatus': status},
      },
    ],
  });

  Future<PublishOutcome> publish(
    Reply? thumbnail, {
    bool short = true,
    bool missing = false,
    bool withCover = true,
    String privacy = 'public',
    List<Reply>? checks,
    Duration waitAtMost = const Duration(seconds: 1),
  }) async {
    final (path, bytes) = await videoFile(128);
    final dir = File(path).parent;
    addTearDown(() => dir.delete(recursive: true));
    final cover = File('${dir.path}/cover.jpg');
    if (!missing) await cover.writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
    final checkpoints = <String>[];
    final progress = checks ?? [if (withCover && short && !missing) (_) => processing('succeeded')];
    var polls = 0;
    final platforms = FakePlatforms([
      (
        'POST',
        'upload/youtube/v3/videos',
        (_) => json(
          200,
          {},
          headers: {
            'location': ['https://example.org/session'],
          },
        ),
      ),
      ('PUT', '/session', (_) => json(200, {'id': 'yt1'})),
      ('GET', '/youtube/v3/videos', (o) => progress[polls++](o)),
      if (thumbnail != null) ('POST', '/thumbnails/set', thumbnail),
    ]);
    final client = YouTubeClient(
      http: Dio()..httpClientAdapter = platforms,
      webAuth: FakeWebAuth(),
      server: fakeServer([]),
      pollEvery: Duration.zero,
      waitAtMost: waitAtMost,
    );
    final result = await client.publish(
      SocialPlatform.youtube,
      account,
      PublishRequest(
        path: path,
        facts: VideoFacts(
          width: short ? 1080 : 1920,
          height: short ? 1920 : 1080,
          durationSec: short ? 30 : 181,
          bytes: bytes,
        ),
        caption: 'Example',
        youtubePrivacy: privacy,
        coverPath: withCover ? cover.path : null,
        checkpoint: (kind, id) async => checkpoints.add('$kind $id'),
      ),
      (_) {},
    );
    expect(checkpoints, ['published yt1']);
    expect(platforms.sent.map((s) => '${s.method} ${s.uri.path}'), [
      'POST /upload/youtube/v3/videos',
      'PUT /session',
      for (final _ in progress) 'GET /youtube/v3/videos',
      if (thumbnail != null) 'POST /upload/youtube/v3/thumbnails/set',
    ]);
    for (final query in platforms.sent.where((s) => s.method == 'GET')) {
      expect(query.headers['Authorization'], 'Bearer test');
      expect(query.uri.queryParameters['part'], 'processingDetails');
      expect(query.uri.queryParameters['id'], 'yt1');
    }
    expect(result.confirmed, isTrue);
    expect(result.id, 'yt1');
    if (privacy == 'public') expect(result.coverWarning, result.note);
    if (thumbnail != null) {
      final last = platforms.sent.last;
      expect(last.uri.queryParameters['videoId'], 'yt1');
      expect(last.bytes, 4);
    }
    return result;
  }

  test('an eligible Short can receive a custom thumbnail', () async {
    final result = await publish((_) => json(200, {}));
    expect(result.url, 'https://youtube.com/shorts/yt1');
    expect(result.note, isNull);
  });

  test('waits for the Short to appear and finish processing before sending the cover once', () async {
    final result = await publish(
      (_) => json(200, {}),
      checks: [
        (_) => json(200, {'items': []}),
        (_) => json(200, {
          'items': [{}],
        }),
        (_) => processing('processing'),
        (_) => json(503, {}),
        (_) => processing('succeeded'),
      ],
    );
    expect(result.coverWarning, isNull);
  });

  for (final status in ['failed', 'terminated']) {
    test('a Short with processing status $status keeps the upload ID and skips the cover', () async {
      final result = await publish(null, checks: [(_) => processing(status)]);
      expect(result.coverWarning, contains('stopped processing'));
    });
  }

  test('processing timeout permits a later cover retry without posting a thumbnail too early', () async {
    final result = await publish(
      null,
      checks: [(_) => processing('processing')],
      waitAtMost: Duration.zero,
      privacy: 'unlisted',
    );
    expect(result.coverWarning, contains('still processing'));
    expect(result.note, 'Uploaded as unlisted. ${result.coverWarning}');
  });

  test('processing permission failure leaves the video published', () async {
    final result = await publish(null, checks: [(_) => json(403, {})]);
    expect(result.coverWarning, contains('Reconnect'));
  });

  test('repeated transient processing failures stop without sending a cover', () async {
    final result = await publish(null, checks: List.filled(3, (_) => json(503, {})));
    expect(result.coverWarning, contains('Retry the cover'));
  });

  test('a Short without a selected cover skips both status and thumbnail requests', () async {
    final result = await publish(null, withCover: false);
    expect(result.coverWarning, isNull);
  });

  test('cover-only retry uses an existing video ID without requiring the MP4', () async {
    final dir = await Directory.systemTemp.createTemp('cover-retry');
    addTearDown(() => dir.delete(recursive: true));
    final cover = await File('${dir.path}/cover.jpg').writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
    final platforms = FakePlatforms([
      ('GET', '/youtube/v3/videos', (_) => processing('succeeded')),
      ('POST', '/thumbnails/set', (_) => json(200, {})),
    ]);
    final client = YouTubeClient(
      http: Dio()..httpClientAdapter = platforms,
      webAuth: FakeWebAuth(),
      server: fakeServer([]),
    );
    final warning = await client.applyThumbnail(
      account,
      'existing',
      PublishRequest(
        path: '${dir.path}/missing.mp4',
        facts: const VideoFacts(width: 1080, height: 1920, durationSec: 40, bytes: 10),
        caption: 'Example',
        coverPath: cover.path,
      ),
    );
    expect(warning, isNull);
    expect(platforms.sent, hasLength(2));
    expect(platforms.sent.first.uri.queryParameters['id'], 'existing');
    expect(platforms.sent.last.uri.queryParameters['videoId'], 'existing');
    expect(platforms.sent.last.bytes, 4);
  });

  for (final short in [true, false]) {
    final tab = short ? 'Shorts' : 'Videos';
    test('thumbnail permission failure preserves the video and points to the $tab tab', () async {
      final result = await publish(
        (_) => json(403, {
          'error': {
            'message': "The authenticated user doesn't have permissions to upload and set custom video thumbnails.",
          },
        }),
        short: short,
      );
      expect(result.note, contains('YouTube Studio → Content → $tab'));
      expect(result.note, contains('feature eligibility'));
      expect(result.url, short ? 'https://youtube.com/shorts/yt1' : 'https://youtu.be/yt1');
    });
  }

  test('other thumbnail errors do not imply a verification problem', () async {
    final result = await publish(
      (_) => json(400, {
        'error': {'message': 'Invalid image.'},
      }),
    );
    expect(result.note, contains('Invalid image.'));
    expect(result.note, isNot(contains('verified')));
  });

  test('a missing local cover never fails the uploaded video', () async {
    final result = await publish(null, missing: true);
    expect(result.note, contains('Could not read the cover'));
  });

  test('a lost thumbnail response leaves the upload confirmed', () async {
    final result = await publish(
      (request) => throw DioException(requestOptions: request, type: DioExceptionType.receiveTimeout),
    );
    expect(result.note, contains('Could not confirm the thumbnail'));
    expect(result.url, 'https://youtube.com/shorts/yt1');
  });
}
