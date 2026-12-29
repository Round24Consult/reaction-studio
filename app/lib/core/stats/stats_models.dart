import '../social/social_models.dart';

/// One post and its numbers. A number a platform doesn't give (or this login may not read) is null.
class PostStats {
  const PostStats({
    required this.id,
    this.durationSec,
    this.url,
    this.thumb,
    this.title,
    this.kind,
    this.at,
    this.views,
    this.likes,
    this.comments,
    this.shares,
    this.saves,
    this.reach,
    this.watchSec,
    this.minutes,
  });

  final String id;
  /// Local-only duration for comparing similarly sized videos. Not part of the dashboard payload.
  final int? durationSec;
  final String? url;
  final String? thumb;
  final String? title;

  /// reel, video, short, image, post.
  final String? kind;
  final DateTime? at;
  final int? views;
  final int? likes;
  final int? comments;
  final int? shares;
  final int? saves;
  final int? reach;

  /// Average time watched per view, in seconds.
  final double? watchSec;

  /// Total minutes watched.
  final double? minutes;

  PostStats copyWith({
    int? views,
    int? likes,
    int? comments,
    int? shares,
    int? saves,
    int? reach,
    double? watchSec,
    double? minutes,
  }) => PostStats(
    id: id,
    durationSec: durationSec,
    url: url,
    thumb: thumb,
    title: title,
    kind: kind,
    at: at,
    views: views ?? this.views,
    likes: likes ?? this.likes,
    comments: comments ?? this.comments,
    shares: shares ?? this.shares,
    saves: saves ?? this.saves,
    reach: reach ?? this.reach,
    watchSec: watchSec ?? this.watchSec,
    minutes: minutes ?? this.minutes,
  );

  Map<String, dynamic> toJson() => _clean({
    'id': id,
    'url': url,
    'thumb': thumb,
    'title': clip(title, 480),
    'kind': kind,
    'at': seconds(at),
    'views': views,
    'likes': likes,
    'comments': comments,
    'shares': shares,
    'saves': saves,
    'reach': reach,
    'watch_sec': watchSec,
    'minutes': minutes,
  });
}

/// The account's own numbers. On YouTube, followers are subscribers and views the channel's total.
class ChannelStats {
  const ChannelStats({
    this.name,
    this.followers,
    this.following,
    this.posts,
    this.views,
    this.likes,
    this.views28d,
    this.reach28d,
    this.engaged28d,
  });

  final String? name;
  final int? followers;
  final int? following;
  final int? posts;
  final int? views;
  final int? likes;
  final int? views28d;
  final int? reach28d;
  final int? engaged28d;

  Map<String, dynamic> toJson() => _clean({
    'name': clip(name, 190),
    'followers': followers,
    'following': following,
    'posts': posts,
    'views': views,
    'likes': likes,
    'views_28d': views28d,
    'reach_28d': reach28d,
    'engaged_28d': engaged28d,
  });
}

class CommentItem {
  const CommentItem({
    required this.id,
    this.postId,
    this.postTitle,
    this.author,
    this.text,
    this.at,
    this.likes,
    this.url,
  });

  final String id;
  final String? postId;
  final String? postTitle;
  final String? author;
  final String? text;
  final DateTime? at;
  final int? likes;
  final String? url;

  Map<String, dynamic> toJson() => _clean({
    'id': clip(id, 190),
    'post_id': clip(postId, 190),
    'post_title': clip(postTitle, 480),
    'author': clip(author, 190),
    'text': clip(text, 2000),
    'at': seconds(at),
    'likes': likes,
    'url': url,
  });
}

/// Who watches or follows: shares by country code, age band and gender, as percentages.
class AudienceStats {
  const AudienceStats({this.country = const {}, this.age = const {}, this.gender = const {}});

  final Map<String, double> country;
  final Map<String, double> age;
  final Map<String, double> gender;

  bool get isEmpty => country.isEmpty && age.isEmpty && gender.isEmpty;

  /// Counts or percentages -> percentages, the largest 60 kept.
  static Map<String, double> shares(Map<String, num> raw) {
    final total = raw.values.fold<num>(0, (a, b) => a + b);
    if (total <= 0) return const {};
    final sorted = raw.entries.where((e) => e.value > 0).toList()..sort((a, b) => b.value.compareTo(a.value));
    return {for (final e in sorted.take(60)) e.key: e.value * 100 / total};
  }

  Map<String, dynamic> toJson() => {'country': country, 'age': age, 'gender': gender};
}

/// What one platform gave this time. A failing part becomes a note; a failing platform an error.
class PlatformReport {
  const PlatformReport({
    this.account,
    this.posts = const [],
    this.audience,
    this.comments = const [],
    this.error,
    this.needsReconnect = false,
    this.notes = const [],
    this.fetchedAt,
  });

  factory PlatformReport.failed(String error, {bool needsReconnect = false}) =>
      PlatformReport(error: error, needsReconnect: needsReconnect, fetchedAt: DateTime.now());

  final ChannelStats? account;
  final List<PostStats> posts;
  final AudienceStats? audience;
  final List<CommentItem> comments;
  final String? error;

  /// The login is missing a permission the numbers need, or expired: reconnect in Settings.
  final bool needsReconnect;
  final List<String> notes;
  final DateTime? fetchedAt;

  Map<String, dynamic> toJson() => _clean({
    'account': account?.toJson(),
    'posts': [for (final p in posts.take(200)) p.toJson()],
    'audience': audience == null || audience!.isEmpty ? null : audience!.toJson(),
    'comments': [for (final c in comments.take(200)) c.toJson()],
    'error': clip(error, 2000),
    'needs_reconnect': needsReconnect,
    'notes': [for (final n in notes.take(20)) clip(n, 290)],
    'fetched_at': seconds(fetchedAt),
  });

  static PlatformReport? fromJson(Object? json) {
    if (json is! Map) return null;
    final j = Map<String, dynamic>.from(json);
    final a = j['account'];
    return PlatformReport(
      account: a is Map
          ? ChannelStats(
              name: a['name'] as String?,
              followers: _int(a['followers']),
              following: _int(a['following']),
              posts: _int(a['posts']),
              views: _int(a['views']),
              likes: _int(a['likes']),
              views28d: _int(a['views_28d']),
              reach28d: _int(a['reach_28d']),
              engaged28d: _int(a['engaged_28d']),
            )
          : null,
      posts: [
        for (final p in j['posts'] as List? ?? const [])
          if (p is Map && p['id'] is String)
            PostStats(
              id: p['id'] as String,
              url: p['url'] as String?,
              thumb: p['thumb'] as String?,
              title: p['title'] as String?,
              kind: p['kind'] as String?,
              at: _time(p['at']),
              views: _int(p['views']),
              likes: _int(p['likes']),
              comments: _int(p['comments']),
              shares: _int(p['shares']),
              saves: _int(p['saves']),
              reach: _int(p['reach']),
              watchSec: (p['watch_sec'] as num?)?.toDouble(),
              minutes: (p['minutes'] as num?)?.toDouble(),
            ),
      ],
      error: j['error'] as String?,
      needsReconnect: j['needs_reconnect'] as bool? ?? false,
      notes: [for (final n in j['notes'] as List? ?? const []) '$n'],
      fetchedAt: _time(j['fetched_at']),
    );
  }
}

/// What's left on an AI service's key (never the key itself).
class KeyBalance {
  const KeyBalance({
    required this.service,
    required this.label,
    this.plan,
    this.used,
    this.limit,
    this.remaining,
    this.unit,
    this.resetsAt,
    this.error,
    this.url,
  });

  final String service;
  final String label;
  final String? plan;
  final double? used;
  final double? limit;
  final double? remaining;
  final String? unit;
  final DateTime? resetsAt;
  final String? error;

  /// Where to see or top up the balance.
  final String? url;

  Map<String, dynamic> toJson() => _clean({
    'service': service,
    'label': label,
    'plan': clip(plan, 190),
    'used': used,
    'limit': limit,
    'remaining': remaining,
    'unit': unit,
    'resets_at': seconds(resetsAt),
    'error': clip(error, 2000),
    'url': url,
  });
}

/// A connected login's state (never its tokens).
class LoginHealth {
  const LoginHealth({required this.service, this.name, this.expiresAt, this.refreshable = false, this.problem});

  final SocialService service;
  final String? name;
  final DateTime? expiresAt;

  /// The app renews the access token by itself.
  final bool refreshable;
  final String? problem;

  Map<String, dynamic> toJson() => _clean({
    'service': service.name,
    'label': service.label,
    'name': clip(name, 190),
    'expires_at': seconds(expiresAt),
    'refreshable': refreshable,
    'problem': clip(problem, 2000),
  });
}

/// Which reaction a post came from.
class PostLink {
  const PostLink({required this.platform, required this.id, required this.project, this.title});

  final SocialPlatform platform;
  final String id;
  final String project;
  final String? title;

  Map<String, dynamic> toJson() =>
      _clean({'platform': platform.name, 'id': id, 'project': project, 'title': clip(title, 480)});
}

/// Everything sent to the dashboard in one go.
class StatsSnapshot {
  const StatsSnapshot({
    required this.takenAt,
    required this.tzOffsetMin,
    this.platforms = const {},
    this.keys = const [],
    this.logins = const [],
    this.links = const [],
  });

  final DateTime takenAt;
  final int tzOffsetMin;
  final Map<SocialPlatform, PlatformReport> platforms;
  final List<KeyBalance> keys;
  final List<LoginHealth> logins;
  final List<PostLink> links;

  Map<String, dynamic> toJson() => {
    'version': 1,
    'taken_at': seconds(takenAt),
    'tz_offset_min': tzOffsetMin.clamp(-900, 900),
    'platforms': {for (final e in platforms.entries) e.key.name: e.value.toJson()},
    'keys': [for (final k in keys.take(20)) k.toJson()],
    'logins': [for (final l in logins.take(10)) l.toJson()],
    'links': [for (final l in links.take(5000)) l.toJson()],
  };
}

/// Unix seconds, as the server keeps time.
double? seconds(DateTime? t) => t == null ? null : t.millisecondsSinceEpoch / 1000;

/// Text cut to the server's limits.
String? clip(String? text, int max) => text == null || text.length <= max ? text : text.substring(0, max);

Map<String, dynamic> _clean(Map<String, dynamic> m) => {
  for (final e in m.entries)
    if (e.value != null) e.key: e.value,
};

int? _int(Object? v) => v is int ? v : (v is num ? v.round() : (v is String ? int.tryParse(v) : null));

DateTime? _time(Object? v) =>
    v is num ? DateTime.fromMillisecondsSinceEpoch((v * 1000).round()) : (v is String ? DateTime.tryParse(v) : null);

/// A number from a platform's JSON, which may send it as a string (X, YouTube) or a number.
int? asInt(Object? v) => _int(v);
