import 'package:dio/dio.dart';

import '../social/meta_client.dart';
import '../social/social_models.dart';
import 'stats_models.dart';
import 'stats_reader.dart';

/// Instagram and Facebook Page numbers with the Page's token (the login the app posts with).
///
/// Views, reach, saves and audience need instagram_manage_insights; comments need
/// instagram_manage_comments and pages_read_user_content; Facebook video numbers need read_insights.
class MetaStats implements StatsReader {
  MetaStats(this.http, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  final Dio http;
  final DateTime Function() _now;
  static const graph = MetaClient.graph;
  static const postLimit = 50;
  static const insightLimit = 25;
  static const commentPosts = 10;

  @override
  Future<Map<SocialPlatform, PlatformReport>> read(SocialAccount account) async {
    final token = account.str('pageToken');
    final pageId = account.str('pageId');
    if (token == null || pageId == null) {
      final failed = PlatformReport.failed('Connect Instagram & Facebook again in Settings.', needsReconnect: true);
      return {SocialPlatform.instagram: failed, SocialPlatform.facebook: failed};
    }
    final igId = account.str('igId');
    final results = await Future.wait([
      if (igId != null)
        instagram(igId, token).catchError((Object e) => failedReport('Instagram', e))
      else
        Future.value(const PlatformReport()),
      facebook(pageId, token).catchError((Object e) => failedReport('Facebook', e)),
    ]);
    return {if (igId != null) SocialPlatform.instagram: results[0], SocialPlatform.facebook: results[1]};
  }

  // -- Instagram -------------------------------------------------------------------------------

  Future<PlatformReport> instagram(String igId, String token) async {
    final notes = ReportNotes('Instagram');
    final me = await getJson(
      http,
      '$graph/$igId',
      query: {'fields': 'username,followers_count,follows_count,media_count', 'access_token': token},
    );
    final media = await getJson(
      http,
      '$graph/$igId/media',
      query: {
        'fields':
            'id,caption,media_type,media_product_type,permalink,thumbnail_url,media_url,timestamp,like_count,'
            'comments_count',
        'limit': '$postLimit',
        'access_token': token,
      },
    );
    var posts = [for (final m in listOf(media['data'])) _igPost(m)];
    posts = await _withInsights(posts, notes, (p) => _igInsights(p, token), 'views and reach');

    final since = _now().subtract(const Duration(days: 28));
    final totals = await notes.part('28-day views and reach', () async {
      final r = await getJson(
        http,
        '$graph/$igId/insights',
        query: {
          'metric': 'views,reach,accounts_engaged',
          'period': 'day',
          'metric_type': 'total_value',
          'since': '${since.millisecondsSinceEpoch ~/ 1000}',
          'until': '${_now().millisecondsSinceEpoch ~/ 1000}',
          'access_token': token,
        },
      );
      return {for (final m in listOf(r['data'])) m['name'] as String? ?? '': _metricValue(m)};
    });

    final audience = await notes.part('audience', () async {
      final parts = <String, Map<String, num>>{};
      for (final breakdown in ['country', 'age', 'gender']) {
        final r = await getJson(
          http,
          '$graph/$igId/insights',
          query: {
            'metric': 'follower_demographics',
            'period': 'lifetime',
            'metric_type': 'total_value',
            'breakdown': breakdown,
            'access_token': token,
          },
        );
        parts[breakdown] = _breakdown(r);
      }
      return AudienceStats(
        country: AudienceStats.shares(parts['country']!),
        age: AudienceStats.shares(parts['age']!),
        gender: AudienceStats.shares({for (final e in parts['gender']!.entries) _gender(e.key): e.value}),
      );
    });

    final commented = posts.where((p) => (p.comments ?? 0) > 0).take(commentPosts).toList();
    final comments = <CommentItem>[];
    for (final p in commented) {
      final found = await notes.part('comments', () async {
        final r = await getJson(
          http,
          '$graph/${p.id}/comments',
          query: {'fields': 'id,text,username,timestamp,like_count', 'limit': '10', 'access_token': token},
        );
        return [
          for (final c in listOf(r['data']))
            CommentItem(
              id: '${c['id']}',
              postId: p.id,
              postTitle: p.title,
              author: c['username'] as String?,
              text: c['text'] as String?,
              at: DateTime.tryParse('${c['timestamp']}'),
              likes: asInt(c['like_count']),
              url: p.url,
            ),
        ];
      });
      if (found == null) break; // the same refusal would repeat for every post
      comments.addAll(found);
    }

    return PlatformReport(
      account: ChannelStats(
        name: me['username'] == null ? null : '@${me['username']}',
        followers: asInt(me['followers_count']),
        following: asInt(me['follows_count']),
        posts: asInt(me['media_count']),
        views28d: totals?['views'],
        reach28d: totals?['reach'],
        engaged28d: totals?['accounts_engaged'],
      ),
      posts: posts,
      audience: audience,
      comments: _newest(comments),
      needsReconnect: notes.needsReconnect,
      notes: notes.notes,
      fetchedAt: _now(),
    );
  }

  static PostStats _igPost(Map<String, dynamic> m) {
    final type = m['media_type'] as String?;
    final product = m['media_product_type'] as String?;
    return PostStats(
      id: '${m['id']}',
      url: m['permalink'] as String?,
      thumb:
          m['thumbnail_url'] as String? ??
          (type == 'IMAGE' || type == 'CAROUSEL_ALBUM' ? m['media_url'] as String? : null),
      title: firstLine(m['caption'] as String?),
      kind: product == 'REELS' ? 'reel' : (type == 'VIDEO' ? 'video' : (type == 'CAROUSEL_ALBUM' ? 'album' : 'image')),
      at: DateTime.tryParse('${m['timestamp']}'),
      likes: asInt(m['like_count']),
      comments: asInt(m['comments_count']),
    );
  }

  Future<PostStats> _igInsights(PostStats p, String token) async {
    if (p.kind == 'album') return p; // albums have no insights
    final reel = p.kind == 'reel';
    final r = await getJson(
      http,
      '$graph/${p.id}/insights',
      query: {
        'metric': reel ? 'views,reach,saved,shares,ig_reels_avg_watch_time' : 'views,reach,saved,shares',
        'access_token': token,
      },
    );
    final m = {for (final x in listOf(r['data'])) x['name'] as String? ?? '': _metricValue(x)};
    final avgMs = m['ig_reels_avg_watch_time'];
    return p.copyWith(
      views: m['views'],
      reach: m['reach'],
      saves: m['saved'],
      shares: m['shares'],
      watchSec: avgMs == null ? null : avgMs / 1000,
    );
  }

  // -- Facebook --------------------------------------------------------------------------------

  Future<PlatformReport> facebook(String pageId, String token) async {
    final notes = ReportNotes('Facebook');
    final page = await getJson(
      http,
      '$graph/$pageId',
      query: {'fields': 'name,followers_count,fan_count', 'access_token': token},
    );
    final feed = await getJson(
      http,
      '$graph/$pageId/posts',
      query: {
        'fields':
            'id,message,created_time,permalink_url,full_picture,shares,reactions.summary(total_count).limit(0),'
            'comments.summary(total_count).limit(0),attachments{media_type,target{id}}',
        'limit': '$postLimit',
        'access_token': token,
      },
    );
    final postIds = <String, String>{}; // video id -> feed post id, for comments
    final posts = <PostStats>[];
    for (final m in listOf(feed['data'])) {
      final attachment = listOf((m['attachments'] as Map?)?['data']).firstOrNull;
      final type = attachment?['media_type'] as String?;
      final videoId = (attachment?['target'] as Map?)?['id']?.toString();
      final video = type != null && type.contains('video') && videoId != null;
      final link = m['permalink_url'] as String?;
      final id = video ? videoId : '${m['id']}';
      postIds[id] = '${m['id']}';
      posts.add(
        PostStats(
          id: id,
          url: link,
          thumb: m['full_picture'] as String?,
          title: firstLine(m['message'] as String?),
          kind: video ? ((link ?? '').contains('/reel/') ? 'reel' : 'video') : 'post',
          at: DateTime.tryParse('${m['created_time']}'),
          likes: asInt(((m['reactions'] as Map?)?['summary'] as Map?)?['total_count']),
          comments: asInt(((m['comments'] as Map?)?['summary'] as Map?)?['total_count']),
          shares: asInt((m['shares'] as Map?)?['count']),
        ),
      );
    }
    // Reels the feed didn't list (Meta doesn't always put them there), when the Page lets us read them.
    final reels = await _quiet(
      () => getJson(
        http,
        '$graph/$pageId/video_reels',
        query: {
          'fields': 'id,description,created_time,permalink_url,picture',
          'limit': '$postLimit',
          'access_token': token,
        },
      ),
    );
    final have = {for (final p in posts) p.id};
    for (final m in listOf(reels?['data'])) {
      final id = '${m['id']}';
      if (have.contains(id)) continue;
      final link = m['permalink_url'] as String?;
      posts.add(
        PostStats(
          id: id,
          url: link == null
              ? 'https://www.facebook.com/reel/$id'
              : (link.startsWith('http') ? link : 'https://www.facebook.com$link'),
          thumb: m['picture'] as String?,
          title: firstLine(m['description'] as String?),
          kind: 'reel',
          at: DateTime.tryParse('${m['created_time']}'),
        ),
      );
    }
    posts.sort((a, b) => (b.at ?? DateTime(0)).compareTo(a.at ?? DateTime(0)));
    final withViews = await _withInsights(
      posts.take(postLimit).toList(),
      notes,
      (p) => p.kind == 'reel' || p.kind == 'video' ? _fbVideoInsights(p, token) : Future.value(p),
      'video views',
    );

    final comments = <CommentItem>[];
    for (final p in withViews.where((p) => (p.comments ?? 0) > 0).take(commentPosts)) {
      final found = await notes.part('comments', () async {
        final r = await getJson(
          http,
          '$graph/${postIds[p.id] ?? p.id}/comments',
          query: {'fields': 'id,message,from,created_time,like_count', 'limit': '10', 'access_token': token},
        );
        return [
          for (final c in listOf(r['data']))
            CommentItem(
              id: '${c['id']}',
              postId: p.id,
              postTitle: p.title,
              author: (c['from'] as Map?)?['name'] as String?,
              text: c['message'] as String?,
              at: DateTime.tryParse('${c['created_time']}'),
              likes: asInt(c['like_count']),
              url: p.url,
            ),
        ];
      });
      if (found == null) break;
      comments.addAll(found);
    }

    return PlatformReport(
      account: ChannelStats(
        name: page['name'] as String?,
        followers: asInt(page['followers_count']) ?? asInt(page['fan_count']),
        posts: withViews.length,
      ),
      posts: withViews,
      comments: _newest(comments),
      needsReconnect: notes.needsReconnect,
      notes: notes.notes,
      fetchedAt: _now(),
    );
  }

  Future<PostStats> _fbVideoInsights(PostStats p, String token) async {
    final r = await getJson(http, '$graph/${p.id}/video_insights', query: {'access_token': token});
    final m = {for (final x in listOf(r['data'])) x['name'] as String? ?? '': _metricValue(x)};
    int? first(List<String> names) => names.map((n) => m[n]).firstWhere((v) => v != null, orElse: () => null);
    final avgMs = first(['post_video_avg_time_watched', 'total_video_avg_time_watched']);
    final totalMs = first(['post_video_view_time', 'total_video_view_total_time']);
    return p.copyWith(
      views: first(['blue_reels_play_count', 'fb_reels_total_plays', 'total_video_views']),
      reach: first(['post_impressions_unique', 'total_video_impressions_unique']),
      watchSec: avgMs == null ? null : avgMs / 1000,
      minutes: totalMs == null ? null : totalMs / 60000,
    );
  }

  // -- shared ----------------------------------------------------------------------------------

  /// Adds numbers to the newest [insightLimit] posts. The first post is asked alone: when the login
  /// lacks the permission, one refusal is enough.
  Future<List<PostStats>> _withInsights(
    List<PostStats> posts,
    ReportNotes notes,
    Future<PostStats> Function(PostStats) insights,
    String what,
  ) async {
    if (posts.isEmpty) return posts;
    final head = posts.take(insightLimit).toList();
    var refused = false;
    Future<PostStats> one(PostStats p) async {
      if (refused) return p;
      try {
        return await insights(p);
      } on DioException catch (e) {
        if (missingPermission(e)) {
          refused = true;
          notes.note(what, e);
        }
        return p; // one post without numbers (too new, or a kind with none) doesn't stop the rest
      }
    }

    final first = await one(head.first);
    final rest = refused ? head.skip(1).toList() : await inBatches(head.skip(1).toList(), one);
    return [first, ...rest, ...posts.skip(insightLimit)];
  }

  Future<Map<String, dynamic>?> _quiet(Future<Map<String, dynamic>> Function() body) async {
    try {
      return await body();
    } on DioException {
      return null;
    }
  }

  /// A metric's number from either shape Meta answers with.
  static int? _metricValue(Map<String, dynamic> metric) {
    final total = metric['total_value'];
    if (total is Map && total['value'] is num) return (total['value'] as num).round();
    final values = listOf(metric['values']);
    if (values.isEmpty) return null;
    final v = values.last['value'];
    return v is num ? v.round() : null;
  }

  static Map<String, num> _breakdown(Map<String, dynamic> reply) {
    final out = <String, num>{};
    for (final m in listOf(reply['data'])) {
      final total = m['total_value'];
      final breakdowns = total is Map ? listOf(total['breakdowns']) : const <Map<String, dynamic>>[];
      for (final b in breakdowns) {
        for (final r in listOf(b['results'])) {
          final dims = r['dimension_values'];
          final key = dims is List && dims.isNotEmpty ? '${dims.first}' : null;
          final value = r['value'];
          if (key != null && value is num) out[key] = (out[key] ?? 0) + value;
        }
      }
    }
    return out;
  }

  static String _gender(String code) => switch (code.toUpperCase()) {
    'F' => 'Women',
    'M' => 'Men',
    _ => 'Not given',
  };

  static List<CommentItem> _newest(List<CommentItem> comments) =>
      (comments..sort((a, b) => (b.at ?? DateTime(0)).compareTo(a.at ?? DateTime(0)))).take(50).toList();
}
