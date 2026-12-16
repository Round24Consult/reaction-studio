import 'package:dio/dio.dart';

import '../social/http_errors.dart';
import '../social/social_models.dart';
import '../social/x_client.dart';
import 'stats_models.dart';
import 'stats_reader.dart';

/// Your X profile and latest posts. X bills every read, so the app asks at most once a day (see
/// StatsSync) and only for the 20 newest posts.
class XStats implements StatsReader {
  XStats(this.http, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  final Dio http;
  final DateTime Function() _now;
  static const api = XClient.api;
  static const latest = 20;
  static const noCredits = 'X needs API credits to read your posts: add some in the X developer console.';

  @override
  Future<Map<SocialPlatform, PlatformReport>> read(SocialAccount account) async {
    try {
      return {SocialPlatform.x: await profile(account.str('accessToken') ?? '')};
    } on DioException catch (e) {
      if (outOfCredits(e)) return {SocialPlatform.x: PlatformReport.failed(noCredits)};
      return {SocialPlatform.x: failedReport('X', e)};
    } catch (e) {
      return {SocialPlatform.x: failedReport('X', e)};
    }
  }

  /// X refuses reads when the developer account has no credits left or hit its spending cap.
  static bool outOfCredits(DioException e) {
    if (e.response?.statusCode == 402) return true;
    final data = e.response?.data;
    final text = '${platformMessage(data) ?? ''} ${data is Map ? '${data['type'] ?? ''} ${data['title'] ?? ''}' : ''}'
        .toLowerCase();
    return text.contains('credit') || text.contains('spend-cap') || text.contains('spend cap');
  }

  Future<PlatformReport> profile(String token) async {
    final auth = {'Authorization': 'Bearer $token'};
    final me = await getJson(http, '$api/users/me', query: {'user.fields': 'public_metrics'}, headers: auth);
    final user = me['data'] as Map? ?? const {};
    final metrics = user['public_metrics'] as Map? ?? const {};
    final query = {
      'max_results': '$latest',
      'exclude': 'replies',
      'expansions': 'attachments.media_keys',
      'media.fields': 'preview_image_url,url',
    };
    const fields = 'created_at,public_metrics,attachments';
    Map<String, dynamic> timeline;
    try {
      timeline = await getJson(
        http,
        '$api/users/${user['id']}/tweets',
        query: {...query, 'tweet.fields': fields},
        headers: auth,
      );
    } on DioException catch (e) {
      // X's newer docs call them posts; ask again with that name if the old one is refused.
      if (e.response?.statusCode != 400 || !'${e.response?.data}'.contains('tweet.fields')) rethrow;
      timeline = await getJson(
        http,
        '$api/users/${user['id']}/tweets',
        query: {...query, 'post.fields': fields},
        headers: auth,
      );
    }
    final media = {for (final m in listOf((timeline['includes'] as Map?)?['media'])) '${m['media_key']}': m};
    final posts = [
      for (final t in listOf(timeline['data']))
        _post(t, media[(((t['attachments'] as Map?)?['media_keys'] as List?) ?? const []).firstOrNull]),
    ];
    return PlatformReport(
      account: ChannelStats(
        name: user['username'] == null ? null : '@${user['username']}',
        followers: asInt(metrics['followers_count']),
        following: asInt(metrics['following_count']),
        posts: asInt(metrics['tweet_count'] ?? metrics['post_count']),
      ),
      posts: posts,
      fetchedAt: _now(),
    );
  }

  static PostStats _post(Map<String, dynamic> t, Map<String, dynamic>? media) {
    final m = t['public_metrics'] as Map? ?? const {};
    final reposts = asInt(m['retweet_count'] ?? m['repost_count']);
    final quotes = asInt(m['quote_count']);
    return PostStats(
      id: '${t['id']}',
      url: 'https://x.com/i/web/status/${t['id']}',
      thumb: (media?['preview_image_url'] ?? media?['url']) as String?,
      title: firstLine(t['text'] as String?),
      kind: media == null ? 'post' : (media['type'] == 'photo' ? 'image' : 'video'),
      at: DateTime.tryParse('${t['created_at']}'),
      views: asInt(m['impression_count']),
      likes: asInt(m['like_count']),
      comments: asInt(m['reply_count']),
      shares: reposts == null && quotes == null ? null : (reposts ?? 0) + (quotes ?? 0),
      saves: asInt(m['bookmark_count']),
    );
  }
}
