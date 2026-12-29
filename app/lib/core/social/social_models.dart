/// Where a finished video can be posted.
enum SocialPlatform {
  instagram('Instagram'),
  facebook('Facebook'),
  youtube('YouTube'),
  x('X'),
  tiktok('TikTok');

  const SocialPlatform(this.label);
  final String label;

  /// TikTok inbox drafts leave the cover choice to the TikTok app.
  bool get supportsCover => switch (this) {
    instagram || facebook || youtube || x => true,
    tiktok => false,
  };

  /// The login that posts here.
  SocialService get service => switch (this) {
    SocialPlatform.instagram || SocialPlatform.facebook => SocialService.meta,
    SocialPlatform.youtube => SocialService.youtube,
    SocialPlatform.x => SocialService.x,
    SocialPlatform.tiktok => SocialService.tiktok,
  };
}

/// One login. Meta's covers both Instagram and the Facebook Page.
enum SocialService {
  meta('Instagram & Facebook', [SocialPlatform.instagram, SocialPlatform.facebook]),
  youtube('YouTube', [SocialPlatform.youtube]),
  x('X', [SocialPlatform.x]),
  tiktok('TikTok', [SocialPlatform.tiktok]);

  const SocialService(this.label, this.platforms);
  final String label;
  final List<SocialPlatform> platforms;
}

/// A connected login: what to show and the tokens and ids it needs (kept in the Keychain).
class SocialAccount {
  const SocialAccount({required this.service, required this.name, required this.data});

  final SocialService service;

  /// For example "My Page · @me" or "@me".
  final String name;
  final Map<String, dynamic> data;

  String get connectionId => '${service.name}:${str('pageId') ?? str('channelId') ?? str('userId') ?? str('openId') ?? name}';


  String? str(String key) => data[key] as String?;

  /// When the access token stops working, if it does.
  DateTime? get expiresAt {
    final ms = data['expiresAt'] as int?;
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  bool get needsRefresh {
    final at = expiresAt;
    return at != null && DateTime.now().isAfter(at.subtract(const Duration(minutes: 2)));
  }

  /// Instagram is only there when the Page has a linked Instagram professional account.
  bool covers(SocialPlatform platform) =>
      service.platforms.contains(platform) && (platform != SocialPlatform.instagram || str('igId') != null);

  SocialAccount copyWith({String? name, Map<String, dynamic>? data}) =>
      SocialAccount(service: service, name: name ?? this.name, data: data ?? this.data);

  Map<String, dynamic> toJson() => {'service': service.name, 'name': name, 'data': data};

  static SocialAccount fromJson(Map<String, dynamic> j) => SocialAccount(
    service: SocialService.values.byName(j['service'] as String),
    name: j['name'] as String? ?? '',
    data: Map<String, dynamic>.from(j['data'] as Map? ?? const {}),
  );
}

/// The facts about a video that decide where and how it can be posted.
class VideoFacts {
  const VideoFacts({required this.width, required this.height, required this.durationSec, required this.bytes});

  final int width;
  final int height;
  final double durationSec;
  final int bytes;

  bool get vertical => height > width;
}

/// How a video goes to a platform, or why it can't.
class PublishPlan {
  const PublishPlan(this.platform, {required this.kind, this.problem});

  final SocialPlatform platform;

  /// "Reel", "Short", "Video", "Post" or "Draft".
  final String kind;

  /// Why it can't be posted there, or null.
  final String? problem;

  bool get ok => problem == null;
}

/// Each platform's rules for an uploaded video.
PublishPlan planFor(SocialPlatform platform, VideoFacts v) {
  final d = v.durationSec;
  String? outside(double min, double max, String what) =>
      d < min || d > max ? '$what must be ${_len(min)} to ${_len(max)} long.' : null;
  switch (platform) {
    case SocialPlatform.instagram:
      return PublishPlan(platform, kind: 'Reel', problem: outside(3, 15 * 60, 'Reels'));
    case SocialPlatform.facebook:
      if (v.vertical && d >= 3 && d <= 90) return PublishPlan(platform, kind: 'Reel');
      return PublishPlan(platform, kind: 'Video', problem: outside(1, 20 * 60, 'Page videos'));
    case SocialPlatform.youtube:
      return PublishPlan(platform, kind: v.height >= v.width && d <= 180 ? 'Short' : 'Video');
    case SocialPlatform.x:
      return PublishPlan(
        platform,
        kind: 'Post',
        problem: d > 140 ? 'X allows 2 min 20 s (longer needs X Premium).' : null,
      );
    case SocialPlatform.tiktok:
      return PublishPlan(platform, kind: 'Draft', problem: outside(3, 10 * 60, 'TikTok videos'));
  }
}

String _len(double s) {
  if (s < 60) return '${s.round()} s';
  final m = (s / 60).floor();
  final r = (s % 60).round();
  return r == 0 ? '$m min' : '$m min $r s';
}

/// What happened when posting to one platform.
class PublishOutcome {
  const PublishOutcome({this.url, this.note, this.id, this.confirmed = true, this.draft = false, this.coverWarning});

  final bool confirmed;
  final bool draft;

  /// Link to the post, when the platform gives one.
  final String? url;

  /// The platform's id for the post (Instagram media, Facebook video, YouTube video, X post), so
  /// the dashboard can find its numbers later. TikTok gives none for an inbox draft.
  final String? id;

  /// For example "Open TikTok to finish posting".
  final String? note;

  /// A separate cover request can fail after the video is already published.
  final String? coverWarning;
}

class SocialException implements Exception {
  SocialException(this.message, {this.needsReconnect = false});

  final String message;

  /// The login expired or was revoked: connect again in Settings.
  final bool needsReconnect;

  @override
  String toString() => message;
}

/// A particular page/channel, rather than a platform-wide checkbox.
class PublishDestination {
  const PublishDestination({required this.account, required this.platform});
  final SocialAccount account;
  final SocialPlatform platform;
  String get id => '${platform.name}:${account.connectionId}';
  String get label => '${platform.label} · ${account.name}';
}
