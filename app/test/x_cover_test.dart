import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/social/x_client.dart';

import 'social_test.dart' show FakePlatforms, FakeWebAuth, Reply, fakeServer, json, videoFile;

void main() {
  const videoId = '1895000000000000000';
  const imageId = '1907593834776899585';
  final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);

  Future<PublishOutcome> publish({bool cover = true, Reply? upload, Reply? metadata}) async {
    final (path, bytes) = await videoFile(128);
    addTearDown(() => File(path).parent.delete(recursive: true));
    final checkpoints = <String>[];
    final requests = <RequestOptions>[];
    ResponseBody accepted(String id) => json(200, {
      'data': {'id': id},
    });
    final platforms = FakePlatforms([
      ('POST', '/upload/initialize', (_) => accepted(videoId)),
      ('POST', '/upload/$videoId/append', (_) => json(204, {})),
      (
        'POST',
        '/upload/$videoId/finalize',
        (_) => json(200, {
          'data': {
            'id': videoId,
            'processing_info': {'state': 'pending'},
          },
        }),
      ),
      ('GET', 'command=STATUS', (_) => accepted(videoId)),
      ('POST', '/2/media/upload', upload ?? (_) => accepted(imageId)),
      ('POST', '/2/media/metadata', metadata ?? (_) => accepted(videoId)),
      ('POST', '/2/tweets', (_) => accepted('post')),
    ]);
    final http = Dio()..httpClientAdapter = platforms;
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.next(options);
        },
      ),
    );
    final result =
        await XClient(
          http: http,
          webAuth: FakeWebAuth(),
          server: fakeServer([]),
          pollEvery: Duration.zero,
          retryPause: Duration.zero,
        ).publish(
          SocialPlatform.x,
          const SocialAccount(service: SocialService.x, name: '@me', data: {'accessToken': 'test'}),
          PublishRequest(
            path: path,
            facts: VideoFacts(width: 1080, height: 1920, durationSec: 30, bytes: bytes),
            caption: 'Watch this',
            coverBytes: cover ? jpeg : null,
            checkpoint: (kind, id) async => checkpoints.add('$kind $id'),
          ),
          (_) {},
        );
    expect(checkpoints, ['media $videoId', 'published post']);
    expect(requests.map((r) => '${r.method} ${r.uri.path}'), [
      'POST /2/media/upload/initialize',
      'POST /2/media/upload/$videoId/append',
      'POST /2/media/upload/$videoId/finalize',
      'GET /2/media/upload',
      if (cover) 'POST /2/media/upload',
      if (cover && upload == null) 'POST /2/media/metadata',
      'POST /2/tweets',
    ]);
    for (final r in requests) {
      expect(r.headers['Authorization'], 'Bearer test');
      expect(r.uri.host, 'api.x.com');
    }
    if (cover) {
      final form = requests[4].data as FormData;
      expect(Map.fromEntries(form.fields), {'media_category': 'tweet_image'});
      expect(form.files.single.key, 'media');
      final file = form.files.single.value;
      expect(file.contentType.toString(), 'image/jpeg');
      expect(await file.clone().finalize().expand((b) => b).toList(), jpeg);
      if (upload == null) {
        expect(requests[5].data, {
          'id': videoId,
          'metadata': {
            'preview_image': {
              'media_key': {'media': 1907593834776899585, 'media_category': 'PreviewImage'},
            },
          },
        });
        expect(requests[5].contentType, Headers.jsonContentType);
      }
    }
    expect(requests.last.data['media'], {
      'media_ids': [videoId],
    });
    expect(result.confirmed, isTrue);
    expect(result.id, 'post');
    expect(result.url, 'https://x.com/i/web/status/post');
    expect(result.note, result.coverWarning);
    return result;
  }

  test('X associates the JPEG with the processed video before publishing once', () async {
    final result = await publish(
      metadata: (_) => json(200, {
        'data': {
          'id': videoId,
          'associated_metadata': {
            'preview_image': {
              'media_key': {'media': 1907593834776899585, 'media_category': 'PreviewImage'},
            },
          },
        },
      }),
    );
    expect(result.coverWarning, isNull);
    expect((await publish()).coverWarning, isNull);
  });

  test('X makes no extra requests without a cover', () async {
    expect((await publish(cover: false)).coverWarning, isNull);
  });

  test('X image upload failure or missing ID skips metadata and keeps the post', () async {
    for (final reply in <Reply>[
      (_) => json(503, {}),
      (_) => json(200, {'data': {}}),
    ]) {
      expect((await publish(upload: reply)).coverWarning, isNotNull);
    }
  });

  test('X metadata failures keep the post and show a warning without leaking platform errors', () async {
    for (final reply in <Reply>[
      (_) => json(403, {'message': 'private info'}),
      (_) => throw const SocketException('private info'),
      (_) => json(200, {
        'data': {'id': videoId, 'associated_metadata': {}},
      }),
      (_) => json(200, {
        'data': {'id': videoId},
        'errors': [
          {'detail': 'private info'},
        ],
      }),
      (_) => json(200, {
        'data': {'id': imageId},
      }),
    ]) {
      final warning = (await publish(metadata: reply)).coverWarning;
      expect(warning, contains('cover'));
      expect(warning, isNot(contains('private info')));
    }
  });
}
