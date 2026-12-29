import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/ai/ai_services.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/social/http_errors.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/stats/ai_balances.dart';
import 'package:reaction_studio/core/stats/meta_stats.dart';
import 'package:reaction_studio/core/stats/stats_models.dart';
import 'package:reaction_studio/core/stats/stats_reader.dart';
import 'package:reaction_studio/core/stats/stats_sync.dart';
import 'package:reaction_studio/core/stats/tiktok_stats.dart';
import 'package:reaction_studio/core/stats/x_stats.dart';
import 'package:reaction_studio/core/stats/youtube_stats.dart';

typedef Reply = ResponseBody Function(RequestOptions o);

/// Answers platform requests from a table of (method, url part) -> reply; the first match wins.
class FakePlatforms implements HttpClientAdapter {
  FakePlatforms(this.routes);
  final List<(String, String, Reply)> routes;
  final List<RequestOptions> sent = [];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    sent.add(o);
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

ResponseBody json(int status, Object body) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

Dio dioWith(FakePlatforms fake) => Dio()
  ..httpClientAdapter = fake
  ..interceptors.add(JsonAnyContentType());

final now = DateTime.utc(2026, 12, 16, 12);
DateTime clock() => now;

const meta = SocialAccount(
  service: SocialService.meta,
  name: 'Page · @me',
  data: {'pageId': 'page1', 'pageToken': 'pt', 'igId': 'ig1'},
);

ResponseBody metaRefusal(RequestOptions o) => json(403, {
  'error': {'message': '(#10) Application does not have permission for this action', 'code': 10},
});

List<(String, String, Reply)> instagramRoutes({bool insights = true}) => [
  (
    'GET',
    '/ig1/media',
    (o) => json(200, {
      'data': [
        {
          'id': 'm1',
          'caption': 'Reacting to the final\n#football',
          'media_type': 'VIDEO',
          'media_product_type': 'REELS',
          'permalink': 'https://www.instagram.com/reel/m1/',
          'thumbnail_url': 'https://cdn.example/m1.jpg',
          'timestamp': '2026-12-10T18:00:00+0000',
          'like_count': 120,
          'comments_count': 3,
        },
        {
          'id': 'm2',
          'caption': 'Album',
          'media_type': 'CAROUSEL_ALBUM',
          'media_product_type': 'FEED',
          'media_url': 'https://cdn.example/m2.jpg',
          'timestamp': '2026-12-01T10:00:00+0000',
          'like_count': 5,
          'comments_count': 0,
        },
      ],
    }),
  ),
  (
    'GET',
    '/m1/insights',
    insights
        ? (o) => json(200, {
            'data': [
              {
                'name': 'views',
                'values': [
                  {'value': 5400},
                ],
              },
              {
                'name': 'reach',
                'values': [
                  {'value': 4000},
                ],
              },
              {
                'name': 'saved',
                'values': [
                  {'value': 30},
                ],
              },
              {
                'name': 'shares',
                'values': [
                  {'value': 12},
                ],
              },
              {
                'name': 'ig_reels_avg_watch_time',
                'values': [
                  {'value': 6500},
                ],
              },
            ],
          })
        : metaRefusal,
  ),
  (
    'GET',
    'breakdown=country',
    insights
        ? (o) => json(200, {
            'data': [
              {
                'name': 'follower_demographics',
                'total_value': {
                  'breakdowns': [
                    {
                      'results': [
                        {
                          'dimension_values': ['NG'],
                          'value': 300,
                        },
                        {
                          'dimension_values': ['GB'],
                          'value': 100,
                        },
                      ],
                    },
                  ],
                },
              },
            ],
          })
        : metaRefusal,
  ),
  (
    'GET',
    'breakdown=age',
    (o) => json(200, {
      'data': [
        {
          'name': 'follower_demographics',
          'total_value': {
            'breakdowns': [
              {
                'results': [
                  {
                    'dimension_values': ['18-24'],
                    'value': 1,
                  },
                  {
                    'dimension_values': ['25-34'],
                    'value': 3,
                  },
                ],
              },
            ],
          },
        },
      ],
    }),
  ),
  (
    'GET',
    'breakdown=gender',
    (o) => json(200, {
      'data': [
        {
          'name': 'follower_demographics',
          'total_value': {
            'breakdowns': [
              {
                'results': [
                  {
                    'dimension_values': ['F'],
                    'value': 1,
                  },
                  {
                    'dimension_values': ['M'],
                    'value': 1,
                  },
                ],
              },
            ],
          },
        },
      ],
    }),
  ),
  (
    'GET',
    '/ig1/insights',
    insights
        ? (o) => json(200, {
            'data': [
              {
                'name': 'views',
                'total_value': {'value': 90000},
              },
              {
                'name': 'reach',
                'total_value': {'value': 20000},
              },
              {
                'name': 'accounts_engaged',
                'total_value': {'value': 700},
              },
            ],
          })
        : metaRefusal,
  ),
  (
    'GET',
    '/m1/comments',
    (o) => json(200, {
      'data': [
        {'id': 'c1', 'text': 'So true', 'username': 'fan1', 'timestamp': '2026-12-11T08:00:00+0000', 'like_count': 2},
      ],
    }),
  ),
  (
    'GET',
    '/ig1?',
    (o) => json(200, {'username': 'me', 'followers_count': 1500, 'follows_count': 80, 'media_count': 42}),
  ),
];

List<(String, String, Reply)> facebookRoutes() => [
  (
    'GET',
    '/page1/posts',
    (o) => json(200, {
      'data': [
        {
          'id': 'page1_p1',
          'message': 'Reel post',
          'created_time': '2026-12-12T10:00:00+0000',
          'permalink_url': 'https://www.facebook.com/reel/v9',
          'full_picture': 'https://cdn.example/v9.jpg',
          'shares': {'count': 4},
          'reactions': {
            'summary': {'total_count': 33},
          },
          'comments': {
            'summary': {'total_count': 0},
          },
          'attachments': {
            'data': [
              {
                'media_type': 'video',
                'target': {'id': 'v9'},
              },
            ],
          },
        },
        {
          'id': 'page1_p2',
          'message': 'A text post',
          'created_time': '2026-12-02T10:00:00+0000',
          'reactions': {
            'summary': {'total_count': 2},
          },
          'comments': {
            'summary': {'total_count': 0},
          },
        },
      ],
    }),
  ),
  (
    'GET',
    '/page1/video_reels',
    (o) => json(400, {
      'error': {'message': 'Unsupported get request', 'code': 100},
    }),
  ),
  (
    'GET',
    '/v9/video_insights',
    (o) => json(200, {
      'data': [
        {
          'name': 'blue_reels_play_count',
          'values': [
            {'value': 2100},
          ],
        },
        {
          'name': 'post_video_avg_time_watched',
          'values': [
            {'value': 4000},
          ],
        },
        {
          'name': 'post_impressions_unique',
          'values': [
            {'value': 1800},
          ],
        },
      ],
    }),
  ),
  ('GET', '/page1?', (o) => json(200, {'name': 'My Page', 'followers_count': 640})),
];

void main() {
  group('Instagram and Facebook', () {
    test('posts, insights, totals, audience and comments', () async {
      final fake = FakePlatforms([...instagramRoutes(), ...facebookRoutes()]);
      final reports = await MetaStats(dioWith(fake), clock: clock).read(meta);
      final ig = reports[SocialPlatform.instagram]!;
      expect(ig.error, isNull);
      expect(ig.account!.name, '@me');
      expect(ig.account!.followers, 1500);
      expect(ig.account!.views28d, 90000);
      expect(ig.posts.first.views, 5400);
      expect(ig.posts.first.watchSec, 6.5);
      expect(ig.posts.first.title, 'Reacting to the final');
      expect(ig.posts.first.kind, 'reel');
      expect(ig.posts.last.views, isNull, reason: 'albums have no insights');
      expect(ig.audience!.country['NG'], 75);
      expect(ig.audience!.gender, {'Women': 50, 'Men': 50});
      expect(ig.comments.single.author, 'fan1');
      expect(ig.needsReconnect, isFalse);

      final fb = reports[SocialPlatform.facebook]!;
      expect(fb.account!.followers, 640);
      expect(fb.posts.first.id, 'v9', reason: 'video posts go by their video id, which posting remembers');
      expect(fb.posts.first.views, 2100);
      expect(fb.posts.first.watchSec, 4);
      expect(fb.posts.first.likes, 33);
      expect(fb.posts.first.shares, 4);
      expect(fb.posts.last.kind, 'post');
      expect(fb.notes, isEmpty, reason: 'an unreadable Reels list is skipped quietly');
    });

    test('an old login without the insights permission still gives likes and asks to reconnect', () async {
      final fake = FakePlatforms([...instagramRoutes(insights: false), ...facebookRoutes()]);
      final ig = (await MetaStats(dioWith(fake), clock: clock).read(meta))[SocialPlatform.instagram]!;
      expect(ig.error, isNull);
      expect(ig.posts.first.likes, 120);
      expect(ig.posts.first.views, isNull);
      expect(ig.needsReconnect, isTrue);
      expect(ig.notes.first, contains('Reconnect Instagram'));
      expect(
        fake.sent.where((o) => o.uri.path.endsWith('/insights') && o.uri.path.contains('/m')).length,
        1,
        reason: 'one refusal is enough',
      );
    });

    test('an expired Page token fails both platforms with a reconnect', () async {
      final fake = FakePlatforms([
        (
          'GET',
          '',
          (o) => json(400, {
            'error': {'message': 'Error validating access token: Session has expired', 'code': 190},
          }),
        ),
      ]);
      final reports = await MetaStats(dioWith(fake), clock: clock).read(meta);
      expect(reports[SocialPlatform.instagram]!.needsReconnect, isTrue);
      expect(reports[SocialPlatform.facebook]!.error, contains('Reconnect'));
    });
  });

  test('YouTube: channel, videos, watch time, audience and comments', () async {
    final fake = FakePlatforms([
      (
        'GET',
        '/youtube/v3/channels',
        (o) => json(200, {
          'items': [
            {
              'id': 'UC1',
              'snippet': {'title': 'My channel'},
              'statistics': {'subscriberCount': '300', 'viewCount': '120000', 'videoCount': '25'},
              'contentDetails': {
                'relatedPlaylists': {'uploads': 'UU1'},
              },
            },
          ],
        }),
      ),
      (
        'GET',
        '/playlistItems',
        (o) => json(200, {
          'items': [
            {
              'contentDetails': {'videoId': 'yt1'},
            },
            {
              'contentDetails': {'videoId': 'yt2'},
            },
          ],
        }),
      ),
      (
        'GET',
        '/youtube/v3/videos',
        (o) => json(200, {
          'items': [
            {
              'id': 'yt1',
              'snippet': {
                'title': 'Short one',
                'publishedAt': '2026-12-10T10:00:00Z',
                'thumbnails': {
                  'medium': {'url': 'https://i.ytimg.com/yt1.jpg'},
                },
              },
              'statistics': {'viewCount': '4000', 'likeCount': '100', 'commentCount': '8'},
              'contentDetails': {'duration': 'PT45S'},
            },
            {
              'id': 'yt2',
              'snippet': {'title': 'Long one', 'publishedAt': '2026-11-10T10:00:00Z'},
              'statistics': {'viewCount': '900'},
              'contentDetails': {'duration': 'PT12M3S'},
            },
          ],
        }),
      ),
      (
        'GET',
        'dimensions=video',
        (o) => json(200, {
          'columnHeaders': [
            {'name': 'video'},
            {'name': 'views'},
            {'name': 'estimatedMinutesWatched'},
            {'name': 'averageViewDuration'},
            {'name': 'shares'},
          ],
          'rows': [
            ['yt1', 4000, 210.5, 21, 7],
          ],
        }),
      ),
      (
        'GET',
        'dimensions=ageGroup',
        (o) => json(200, {
          'columnHeaders': [
            {'name': 'ageGroup'},
            {'name': 'gender'},
            {'name': 'viewerPercentage'},
          ],
          'rows': [
            ['age18-24', 'male', 30.0],
            ['age18-24', 'female', 20.0],
            ['age25-34', 'male', 50.0],
          ],
        }),
      ),
      (
        'GET',
        'dimensions=country',
        (o) => json(200, {
          'columnHeaders': [
            {'name': 'country'},
            {'name': 'views'},
          ],
          'rows': [
            ['NG', 600],
            ['US', 400],
          ],
        }),
      ),
      (
        'GET',
        '/commentThreads',
        (o) => json(200, {
          'items': [
            {
              'snippet': {
                'topLevelComment': {
                  'id': 'cm1',
                  'snippet': {
                    'videoId': 'yt1',
                    'authorDisplayName': 'Viewer',
                    'textOriginal': 'Haha <b>yes</b>',
                    'publishedAt': '2026-12-11T10:00:00Z',
                    'likeCount': 4,
                  },
                },
              },
            },
          ],
        }),
      ),
    ]);
    const account = SocialAccount(service: SocialService.youtube, name: 'My channel', data: {'accessToken': 'a'});
    final yt = (await YouTubeStats(dioWith(fake), clock: clock).read(account))[SocialPlatform.youtube]!;
    expect(yt.error, isNull);
    expect(yt.account!.followers, 300);
    expect(yt.account!.views, 120000);
    final short = yt.posts.first;
    expect(short.kind, 'short');
    expect(short.url, 'https://youtube.com/shorts/yt1');
    expect(short.minutes, 210.5);
    expect(short.watchSec, 21);
    expect(short.shares, 7);
    expect(yt.posts.last.kind, 'video');
    expect(yt.audience!.age, {'18-24': 50.0, '25-34': 50.0});
    expect(yt.audience!.gender, {'Men': 80.0, 'Women': 20.0});
    expect(yt.audience!.country['NG'], 60);
    expect(yt.comments.single.postTitle, 'Short one');
    expect(yt.comments.single.text, 'Haha <b>yes</b>', reason: 'plain text: the dashboard escapes it');
    expect(fake.sent.first.headers['Authorization'], 'Bearer a');
  });

  test('YouTube without the analytics scope keeps the video numbers', () async {
    final fake = FakePlatforms([
      (
        'GET',
        '/youtube/v3/channels',
        (o) => json(200, {
          'items': [
            {
              'id': 'UC1',
              'snippet': {'title': 'C'},
              'statistics': {'subscriberCount': '3'},
            },
          ],
        }),
      ),
      (
        'GET',
        'youtubeanalytics',
        (o) => json(403, {
          'error': {'code': 403, 'message': 'Request had insufficient authentication scopes.'},
        }),
      ),
      ('GET', '/commentThreads', (o) => json(200, {'items': []})),
    ]);
    const account = SocialAccount(service: SocialService.youtube, name: 'C', data: {'accessToken': 'a'});
    final yt = (await YouTubeStats(dioWith(fake), clock: clock).read(account))[SocialPlatform.youtube]!;
    expect(yt.account!.followers, 3);
    expect(yt.needsReconnect, isTrue);
    expect(yt.notes, contains('Reconnect YouTube in the app to see watch time.'));
  });

  group('TikTok', () {
    for (final (extra, profile, videos) in [
      ('', false, false),
      (', user.info.stats', true, false),
      (' video.list', false, true),
      (',user.info.stats,video.list', true, true),
    ]) {
      test('only requests granted stats for a draft login$extra', () async {
        final fake = FakePlatforms([
          (
            'GET',
            '/user/info/',
            (o) => json(200, {
              'data': {
                'user': {'display_name': 'Current', 'follower_count': 77},
              },
            }),
          ),
          (
            'POST',
            '/video/list/',
            (o) => json(200, {
              'data': {
                'videos': [
                  {'id': 'tt1'},
                ],
              },
            }),
          ),
        ]);
        final account = SocialAccount(
          service: SocialService.tiktok,
          name: 'Saved',
          data: {'accessToken': 't', 'scope': 'user.info.basic,video.upload$extra'},
        );
        final tt = (await TikTokStats(dioWith(fake), clock: clock).read(account))[SocialPlatform.tiktok]!;
        expect(fake.sent.map((o) => o.uri.path), [if (profile) '/v2/user/info/', if (videos) '/v2/video/list/']);
        expect(tt.account!.name, profile ? 'Current' : 'Saved');
        expect(tt.account!.followers, profile ? 77 : null);
        expect(tt.posts.map((p) => p.id), [if (videos) 'tt1']);
        expect(tt.needsReconnect, isFalse);
        expect(tt.error, isNull);
        expect(tt.notes, isEmpty);
      });
    }

    test('stats and pages of videos', () async {
      var page = 0;
      final fake = FakePlatforms([
        (
          'GET',
          '/user/info/',
          (o) => json(200, {
            'data': {
              'user': {'display_name': 'Me', 'follower_count': 77, 'likes_count': 900, 'video_count': 21},
            },
            'error': {'code': 'ok'},
          }),
        ),
        (
          'POST',
          '/video/list/',
          (o) {
            page++;
            return json(200, {
              'data': {
                'videos': [
                  {
                    'id': 'tt$page',
                    'title': '',
                    'video_description': 'Desc $page',
                    'create_time': 1765800000,
                    'share_url': 'https://www.tiktok.com/@me/video/tt$page',
                    'view_count': 1000 * page,
                    'like_count': 10,
                    'comment_count': 1,
                    'share_count': 2,
                  },
                ],
                'has_more': page < 2,
                'cursor': 1765800000000,
              },
              'error': {'code': 'ok'},
            });
          },
        ),
      ]);
      const account = SocialAccount(service: SocialService.tiktok, name: 'Me', data: {'accessToken': 't'});
      final tt = (await TikTokStats(dioWith(fake), clock: clock).read(account))[SocialPlatform.tiktok]!;
      expect(tt.account!.followers, 77);
      expect(tt.account!.likes, 900);
      expect(tt.posts.map((p) => p.id), ['tt1', 'tt2']);
      expect(tt.posts.first.title, 'Desc 1', reason: 'an empty title falls back to the description');
      expect(tt.posts.last.views, 2000);
      final second = fake.sent.where((o) => o.method == 'POST').last;
      expect((second.data as Map)['cursor'], 1765800000000);
    });

    test('a login from before the stats scopes asks to reconnect', () async {
      final fake = FakePlatforms([
        (
          'GET',
          'follower_count',
          (o) => json(401, {
            'error': {'code': 'scope_not_authorized', 'message': 'The user did not authorize the scope required'},
          }),
        ),
        (
          'GET',
          '/user/info/',
          (o) => json(200, {
            'data': {
              'user': {'display_name': 'Me'},
            },
            'error': {'code': 'ok'},
          }),
        ),
        (
          'POST',
          '/video/list/',
          (o) => json(401, {
            'error': {'code': 'scope_not_authorized', 'message': 'no'},
          }),
        ),
      ]);
      const account = SocialAccount(service: SocialService.tiktok, name: 'Me', data: {'accessToken': 't'});
      final tt = (await TikTokStats(dioWith(fake), clock: clock).read(account))[SocialPlatform.tiktok]!;
      expect(tt.error, isNull);
      expect(tt.account!.name, 'Me');
      expect(tt.needsReconnect, isTrue);
      expect(tt.posts, isEmpty);
    });
  });

  group('X', () {
    const account = SocialAccount(service: SocialService.x, name: '@me', data: {'accessToken': 'x'});

    test('profile and posts', () async {
      final fake = FakePlatforms([
        (
          'GET',
          '/users/me',
          (o) => json(200, {
            'data': {
              'id': 'u1',
              'username': 'me',
              'public_metrics': {'followers_count': 50, 'following_count': 9, 'tweet_count': 300},
            },
          }),
        ),
        (
          'GET',
          '/users/u1/tweets',
          (o) => json(200, {
            'data': [
              {
                'id': 't1',
                'text': 'My reaction',
                'created_at': '2026-12-12T10:00:00.000Z',
                'attachments': {
                  'media_keys': ['k1'],
                },
                'public_metrics': {
                  'impression_count': 800,
                  'like_count': 20,
                  'reply_count': 3,
                  'retweet_count': 2,
                  'quote_count': 1,
                  'bookmark_count': 4,
                },
              },
            ],
            'includes': {
              'media': [
                {'media_key': 'k1', 'type': 'video', 'preview_image_url': 'https://pbs.twimg.com/k1.jpg'},
              ],
            },
          }),
        ),
      ]);
      final x = (await XStats(dioWith(fake), clock: clock).read(account))[SocialPlatform.x]!;
      expect(x.account!.followers, 50);
      expect(x.posts.single.views, 800);
      expect(x.posts.single.shares, 3);
      expect(x.posts.single.saves, 4);
      expect(x.posts.single.thumb, 'https://pbs.twimg.com/k1.jpg');
      expect(fake.sent.last.uri.queryParameters['max_results'], '20');
    });

    test('no credits is said plainly', () async {
      final fake = FakePlatforms([
        (
          'GET',
          '/users/me',
          (o) => json(402, {
            'title': 'CreditsDepleted',
            'detail': 'Your enrolled account does not have any credits to fulfill this request.',
            'type': 'https://api.x.com/2/problems/credits-depleted',
          }),
        ),
      ]);
      final x = (await XStats(dioWith(fake), clock: clock).read(account))[SocialPlatform.x]!;
      expect(x.error, XStats.noCredits);
      expect(x.needsReconnect, isFalse);
    });
  });

  test('AI balances: numbers only, and a key that may not read billing says so', () async {
    final fake = FakePlatforms([
      (
        'GET',
        'api.elevenlabs.io/v1/user/subscription',
        (o) => json(200, {
          'tier': 'creator',
          'character_count': 20000,
          'character_limit': 100000,
          'next_character_count_reset_unix': 1767225600,
        }),
      ),
      (
        'GET',
        'api.heygen.com/v2/user/remaining_quota',
        (o) => json(200, {
          'error': null,
          'data': {'remaining_quota': 3600},
        }),
      ),
      ('GET', 'api.fal.ai/v1/account/billing', (o) => json(403, {'detail': 'Forbidden'})),
    ]);
    final balances = await AiBalances(dioWith(fake)).read({
      AiService.elevenLabs: 'sk_1',
      AiService.heyGen: 'hg',
      AiService.fal: 'fal-key',
      AiService.claude: 'sk-ant',
    });
    final byName = {for (final b in balances) b.service: b};
    expect(byName['elevenlabs']!.remaining, 80000);
    expect(byName['elevenlabs']!.resetsAt, DateTime.fromMillisecondsSinceEpoch(1767225600000));
    expect(byName['heygen']!.remaining, 60);
    expect(byName['fal']!.error, contains('Read-only or Billing'));
    expect(byName['claude']!.remaining, isNull);
    expect(fake.sent.first.headers['xi-api-key'], 'sk_1');
    final sent = jsonEncode([for (final b in balances) b.toJson()]);
    for (final key in ['sk_1', 'fal-key', 'sk-ant']) {
      expect(sent.contains(key), isFalse, reason: 'keys never go to the dashboard');
    }
  });

  group('collecting a snapshot', () {
    ReactionProject project(String id, List<PostRecord> posts) => ReactionProject(
      id: id,
      createdAt: now,
      sourceId: 's',
      sourceFile: 'f',
      sourceTitle: 'Reacting to $id',
      sourceDuration: 10,
      sourceWidth: 1080,
      sourceHeight: 1920,
      sourceFps: 30,
      cameraFile: 'c',
      cameraDuration: 10,
      events: const [],
      aspect: AspectPreset.portrait916,
      layouts: const {},
      posts: posts,
    );

    test('reads each login, keeps X from its last read, links posts and reports login health', () async {
      final fake = FakePlatforms([...instagramRoutes(), ...facebookRoutes()]);
      final http = dioWith(fake);
      final collector = StatsCollector(
        readers: {
          SocialService.meta: MetaStats(http, clock: clock),
          SocialService.x: XStats(http, clock: clock),
        },
        fresh: (a) async => a.service == SocialService.youtube
            ? throw SocialException('Connect YouTube again in Settings.', needsReconnect: true)
            : a,
        balances: AiBalances(http),
        clock: clock,
      );
      const youtube = SocialAccount(
        service: SocialService.youtube,
        name: 'C',
        data: {'refreshToken': 'r', 'expiresAt': 1},
      );
      const x = SocialAccount(service: SocialService.x, name: '@me', data: {'refreshToken': 'r'});
      final cachedX = PlatformReport(
        account: const ChannelStats(followers: 49),
        fetchedAt: now.subtract(const Duration(hours: 5)),
      );
      final snapshot = await collector.collect(
        accounts: {SocialService.meta: meta, SocialService.youtube: youtube, SocialService.x: x},
        readX: false,
        cachedX: PlatformReport.fromJson(jsonDecode(jsonEncode(cachedX.toJson()))),
        projects: [
          project('p1', [PostRecord(platform: 'instagram', id: 'm1', at: now)]),
          project('p2', [PostRecord(platform: 'myspace', id: 'z', at: now)]),
        ],
      );
      expect(snapshot.platforms.keys, containsAll([SocialPlatform.instagram, SocialPlatform.facebook]));
      expect(snapshot.platforms[SocialPlatform.youtube]!.needsReconnect, isTrue);
      expect(snapshot.platforms[SocialPlatform.x]!.account!.followers, 49);
      expect(
        fake.sent.any((o) => o.uri.host == 'api.x.com'),
        isFalse,
        reason: 'X is not asked between its daily reads',
      );
      expect(snapshot.links.single.project, 'p1');
      expect(snapshot.links.single.title, 'Reacting to p1');
      final yt = snapshot.logins.firstWhere((l) => l.service == SocialService.youtube);
      expect(yt.problem, 'Connect YouTube again in Settings.');
      expect(yt.refreshable, isTrue);

      final body = jsonDecode(jsonEncode(snapshot.toJson())) as Map<String, dynamic>;
      expect(body['taken_at'], now.millisecondsSinceEpoch / 1000);
      final igPost = (body['platforms']['instagram']['posts'] as List).first as Map;
      expect(igPost['watch_sec'], 6.5);
      expect(igPost.containsKey('saves'), isTrue);
      expect(jsonEncode(body).contains('"pt"'), isFalse, reason: 'tokens never go to the dashboard');
      expect(StatsSync.problemsOf(snapshot)['YouTube'], 'Connect YouTube again in Settings.');
    });

    test('long text is cut to what the server takes', () {
      final p = PostStats(id: '1', title: 'x' * 900);
      expect((p.toJson()['title'] as String).length, 480);
      expect(clip(null, 3), isNull);
    });
  });

  test('a reaction remembers where it was posted', () {
    final p = ReactionProject(
      id: 'p',
      createdAt: now,
      sourceId: 's',
      sourceFile: 'f',
      sourceTitle: 't',
      sourceDuration: 1,
      sourceWidth: 1,
      sourceHeight: 1,
      sourceFps: 30,
      cameraFile: 'c',
      cameraDuration: 1,
      events: const [],
      aspect: AspectPreset.portrait916,
      layouts: const {},
      posts: [PostRecord(platform: 'youtube', id: 'yt1', url: 'https://youtu.be/yt1', at: now)],
    );
    final back = ReactionProject.fromJson(jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>);
    expect(back.posts.single.id, 'yt1');
    expect(back.posts.single.at, now);
    final old = p.toJson()..remove('posts');
    expect(ReactionProject.fromJson(old).posts, isEmpty);
  });

  test('missingPermission knows each platform\'s refusals', () {
    DioException refusal(int status, Object body) => DioException(
      requestOptions: RequestOptions(),
      response: Response(requestOptions: RequestOptions(), statusCode: status, data: body),
    );
    expect(
      missingPermission(
        refusal(403, {
          'error': {'code': 10, 'message': 'no'},
        }),
      ),
      isTrue,
    );
    expect(
      missingPermission(
        refusal(400, {
          'error': {'code': 100, 'message': 'bad field'},
        }),
      ),
      isFalse,
    );
    expect(
      missingPermission(
        refusal(403, {
          'error': {'code': 403, 'message': 'insufficient authentication scopes'},
        }),
      ),
      isTrue,
    );
    expect(
      missingPermission(
        refusal(401, {
          'error': {'code': 'scope_not_authorized'},
        }),
      ),
      isTrue,
    );
    expect(missingPermission(refusal(500, {})), isFalse);
  });
}
