import 'package:dio/dio.dart';

import '../social/social_models.dart';
import 'stats_models.dart';
import 'stats_reader.dart';

/// Your channel, its latest videos and their numbers (YouTube Data API), plus watch time and
/// audience (YouTube Analytics API, which needs the yt-analytics.readonly scope).
class YouTubeStats implements StatsReader {
  YouTubeStats(this.http, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  final Dio http;
  final DateTime Function() _now;
  static const data = 'https://www.googleapis.com/youtube/v3';
  static const analytics = 'https://youtubeanalytics.googleapis.com/v2/reports';

  @override
  Future<Map<SocialPlatform, PlatformReport>> read(SocialAccount account) async {
    try {
      return {SocialPlatform.youtube: await channel(account.str('accessToken') ?? '')};
    } catch (e) {
      return {SocialPlatform.youtube: failedReport('YouTube', e)};
    }
  }

  static String _day(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  Future<PlatformReport> channel(String token) async {
    final auth = {'Authorization': 'Bearer $token'};
    final notes = ReportNotes('YouTube');
    final me = await getJson(
      http,
      '$data/channels',
      query: {'part': 'snippet,statistics,contentDetails', 'mine': 'true'},
      headers: auth,
    );
    final ch = listOf(me['items']).firstOrNull;
    if (ch == null) throw StatsException('This Google account has no YouTube channel.');
    final stats = ch['statistics'] as Map? ?? const {};
    final uploads = ((ch['contentDetails'] as Map?)?['relatedPlaylists'] as Map?)?['uploads'] as String?;

    var posts = <PostStats>[];
    if (uploads != null) {
      final items = await getJson(
        http,
        '$data/playlistItems',
        query: {'part': 'contentDetails', 'playlistId': uploads, 'maxResults': '50'},
        headers: auth,
      );
      final ids = [for (final i in listOf(items['items'])) (i['contentDetails'] as Map?)?['videoId'] as String?]
          .whereType<String>()
          .toList();
      if (ids.isNotEmpty) {
        final videos = await getJson(
          http,
          '$data/videos',
          query: {'part': 'snippet,statistics,contentDetails', 'id': ids.join(',')},
          headers: auth,
        );
        posts = [for (final v in listOf(videos['items'])) _video(v)];
      }
    }

    final today = _day(_now());
    final watched = await notes.part('watch time', () async {
      final r = await getJson(
        http,
        analytics,
        query: {
          'ids': 'channel==MINE',
          'startDate': '2005-01-01',
          'endDate': today,
          'metrics': 'views,estimatedMinutesWatched,averageViewDuration,shares',
          'dimensions': 'video',
          'sort': '-views',
          'maxResults': '200',
        },
        headers: auth,
      );
      return _rows(r);
    });
    if (watched != null) {
      final byId = {for (final row in watched) '${row['video']}': row};
      posts = [
        for (final p in posts)
          if (byId[p.id] case final row?)
            p.copyWith(
              minutes: (row['estimatedMinutesWatched'] as num?)?.toDouble(),
              watchSec: (row['averageViewDuration'] as num?)?.toDouble(),
              shares: (row['shares'] as num?)?.round(),
            )
          else
            p,
      ];
    }

    final start = _day(_now().subtract(const Duration(days: 90)));
    final audience = await notes.part('audience', () async {
      final people = await getJson(
        http,
        analytics,
        query: {
          'ids': 'channel==MINE',
          'startDate': start,
          'endDate': today,
          'metrics': 'viewerPercentage',
          'dimensions': 'ageGroup,gender',
        },
        headers: auth,
      );
      final countries = await getJson(
        http,
        analytics,
        query: {
          'ids': 'channel==MINE',
          'startDate': start,
          'endDate': today,
          'metrics': 'views',
          'dimensions': 'country',
          'sort': '-views',
          'maxResults': '25',
        },
        headers: auth,
      );
      final age = <String, num>{};
      final gender = <String, num>{};
      for (final row in _rows(people)) {
        final share = row['viewerPercentage'] as num? ?? 0;
        final band = '${row['ageGroup']}'.replaceFirst('age', '');
        final who = switch ('${row['gender']}') {
          'female' => 'Women',
          'male' => 'Men',
          _ => 'Not given',
        };
        age[band] = (age[band] ?? 0) + share;
        gender[who] = (gender[who] ?? 0) + share;
      }
      final bands = age.keys.toList()..sort();
      return AudienceStats(
        country: AudienceStats.shares({
          for (final row in _rows(countries)) '${row['country']}': row['views'] as num? ?? 0,
        }),
        age: {for (final b in bands) b: age[b]!.toDouble()},
        gender: AudienceStats.shares(gender),
      );
    });

    final titles = {for (final p in posts) p.id: p.title};
    final comments = await notes.part('comments', () async {
      final r = await getJson(
        http,
        '$data/commentThreads',
        query: {
          'part': 'snippet',
          'allThreadsRelatedToChannelId': ch['id'],
          'maxResults': '50',
          'order': 'time',
          'textFormat': 'plainText',
        },
        headers: auth,
      );
      return [
        for (final t in listOf(r['items']))
          if (((t['snippet'] as Map?)?['topLevelComment'] as Map?)?['snippet'] case final Map c)
            CommentItem(
              id: '${(t['snippet'] as Map)['topLevelComment']['id']}',
              postId: c['videoId'] as String?,
              postTitle: titles[c['videoId']],
              author: c['authorDisplayName'] as String?,
              text: (c['textOriginal'] ?? c['textDisplay']) as String?,
              at: DateTime.tryParse('${c['publishedAt']}'),
              likes: asInt(c['likeCount']),
              url:
                  'https://www.youtube.com/watch?v=${c['videoId']}&lc=${(t['snippet'] as Map)['topLevelComment']['id']}',
            ),
      ];
    });

    return PlatformReport(
      account: ChannelStats(
        name: (ch['snippet'] as Map?)?['title'] as String?,
        followers: stats['hiddenSubscriberCount'] == true ? null : asInt(stats['subscriberCount']),
        views: asInt(stats['viewCount']),
        posts: asInt(stats['videoCount']),
      ),
      posts: posts,
      audience: audience,
      comments: comments ?? const [],
      needsReconnect: notes.needsReconnect,
      notes: notes.notes,
      fetchedAt: _now(),
    );
  }

  static PostStats _video(Map<String, dynamic> v) {
    final snippet = v['snippet'] as Map? ?? const {};
    final stats = v['statistics'] as Map? ?? const {};
    final thumbs = snippet['thumbnails'] as Map? ?? const {};
    final thumb = (thumbs['medium'] ?? thumbs['default'] ?? thumbs['high']) as Map?;
    final id = '${v['id']}';
    final seconds = _duration('${(v['contentDetails'] as Map?)?['duration']}');
    final short = seconds != null && seconds <= 180;
    return PostStats(
      id: id,
      durationSec: seconds,
      url: short ? 'https://youtube.com/shorts/$id' : 'https://youtu.be/$id',
      thumb: thumb?['url'] as String?,
      title: firstLine(snippet['title'] as String?),
      kind: short ? 'short' : 'video',
      at: DateTime.tryParse('${snippet['publishedAt']}'),
      views: asInt(stats['viewCount']),
      likes: asInt(stats['likeCount']),
      comments: asInt(stats['commentCount']),
    );
  }

  /// "PT1M5S" -> 65.
  static int? _duration(String iso) {
    final m = RegExp(r'^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$').firstMatch(iso);
    if (m == null) return null;
    int part(int i) => int.tryParse(m.group(i) ?? '') ?? 0;
    return part(1) * 3600 + part(2) * 60 + part(3);
  }

  /// A report's rows as maps keyed by column name.
  static List<Map<String, Object?>> _rows(Map<String, dynamic> report) {
    final headers = [for (final h in listOf(report['columnHeaders'])) '${h['name']}'];
    return [
      for (final row in report['rows'] as List? ?? const [])
        if (row is List) {for (var i = 0; i < headers.length && i < row.length; i++) headers[i]: row[i]},
    ];
  }
}
