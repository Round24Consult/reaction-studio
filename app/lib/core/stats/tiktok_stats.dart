import 'package:dio/dio.dart';

import '../social/social_models.dart';
import '../social/tiktok_client.dart';
import 'stats_models.dart';
import 'stats_reader.dart';

/// Follower counts (user.info.stats) and your public videos' numbers (video.list). TikTok shares no
/// comments or audience with apps like this one.
class TikTokStats implements StatsReader {
  TikTokStats(this.http, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  final Dio http;
  final DateTime Function() _now;
  static const api = TikTokClient.api;
  static const pages = 3; // 20 videos a page

  @override
  Future<Map<SocialPlatform, PlatformReport>> read(SocialAccount account) async {
    try {
      return {SocialPlatform.tiktok: await _report(account)};
    } catch (e) {
      return {SocialPlatform.tiktok: failedReport('TikTok', e)};
    }
  }

  Future<PlatformReport> _report(SocialAccount account) async {
    final auth = {'Authorization': 'Bearer ${account.str('accessToken') ?? ''}'};
    // Older logins did not store scopes. Keep trying their existing permissions.
    final scopes = account.str('scope')?.split(RegExp(r'[,\s]+')).toSet();
    bool granted(String scope) => scopes == null || scopes.contains(scope);
    final notes = ReportNotes('TikTok');
    Future<Map<String, dynamic>?> who(String fields) async {
      final data = _checked(await getJson(http, '$api/user/info/', query: {'fields': fields}, headers: auth));
      final user = data['user'];
      return user is Map ? Map<String, dynamic>.from(user) : null;
    }

    Map<String, dynamic>? user;
    if (granted('user.info.stats')) {
      const stats = 'follower_count,following_count,likes_count,video_count';
      final basic = granted('user.info.basic');
      try {
        user = await who(basic ? 'open_id,display_name,$stats' : stats);
      } on DioException catch (e) {
        if (!missingPermission(e)) rethrow;
        notes.missing('followers and likes');
        if (basic) user = await who('open_id,display_name');
      } on StatsException catch (e) {
        if (!e.needsReconnect) rethrow;
        notes.missing('followers and likes');
        if (basic) user = await who('open_id,display_name');
      }
    }

    final posts = await notes.part('your videos', () async {
      final out = <PostStats>[];
      if (!granted('video.list')) return out;
      int? cursor;
      for (var page = 0; page < pages; page++) {
        final r = await http.post<dynamic>(
          '$api/video/list/',
          queryParameters: {
            'fields':
                'id,title,video_description,create_time,cover_image_url,share_url,duration,view_count,like_count,'
                'comment_count,share_count',
          },
          data: {'max_count': 20, 'cursor': ?cursor},
          options: Options(headers: auth, contentType: 'application/json; charset=UTF-8'),
        );
        final data = _checked(r.data is Map ? Map<String, dynamic>.from(r.data as Map) : <String, dynamic>{});
        for (final v in listOf(data['videos'])) {
          final created = asInt(v['create_time']);
          out.add(
            PostStats(
              id: '${v['id']}',
              url: v['share_url'] as String?,
              thumb: v['cover_image_url'] as String?,
              title: firstLine(
                (v['title'] as String?)?.isNotEmpty == true ? v['title'] as String? : v['video_description'] as String?,
              ),
              kind: 'video',
              at: created == null ? null : DateTime.fromMillisecondsSinceEpoch(created * 1000),
              views: asInt(v['view_count']),
              likes: asInt(v['like_count']),
              comments: asInt(v['comment_count']),
              shares: asInt(v['share_count']),
            ),
          );
        }
        if (data['has_more'] != true) break;
        cursor = asInt(data['cursor']);
        if (cursor == null) break;
      }
      return out;
    });

    return PlatformReport(
      account: ChannelStats(
        name: user?['display_name'] as String? ?? account.name,
        followers: asInt(user?['follower_count']),
        following: asInt(user?['following_count']),
        likes: asInt(user?['likes_count']),
        posts: asInt(user?['video_count']),
      ),
      posts: posts ?? const [],
      needsReconnect: notes.needsReconnect,
      notes: notes.notes,
      fetchedAt: _now(),
    );
  }

  /// TikTok answers 200 with an error object; anything but "ok" is a refusal.
  static Map<String, dynamic> _checked(Map<String, dynamic> reply) {
    final error = reply['error'];
    if (error is Map && error['code'] != null && error['code'] != 'ok') {
      final code = '${error['code']}';
      throw StatsException(
        'TikTok: ${error['message'] ?? code}',
        needsReconnect: code.contains('scope') || code.contains('token'),
      );
    }
    final data = reply['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }
}
