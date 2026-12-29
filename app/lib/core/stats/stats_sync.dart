import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ai/ai_services.dart';
import '../features.dart';
import '../models/reaction_project.dart';
import '../providers.dart';
import '../social/http_errors.dart';
import '../social/queue_catalog.dart';
import '../social/social_models.dart';
import 'ai_balances.dart';
import 'meta_stats.dart';
import 'stats_models.dart';
import 'stats_reader.dart';
import 'tiktok_stats.dart';
import 'x_stats.dart';
import 'youtube_stats.dart';

/// How the last send went, for Settings.
class StatsStatus {
  const StatsStatus({this.sentAt, this.error, this.problems = const {}, this.sending = false});

  final DateTime? sentAt;

  /// Why the last send failed, if it did.
  final String? error;

  /// Platform label -> what it couldn't read (for example "Reconnect Instagram to see views").
  final Map<String, String> problems;
  final bool sending;

  StatsStatus copyWith({DateTime? sentAt, String? error, Map<String, String>? problems, bool? sending}) => StatsStatus(
    sentAt: sentAt ?? this.sentAt,
    error: error,
    problems: problems ?? this.problems,
    sending: sending ?? this.sending,
  );

  Map<String, dynamic> toJson() => {'sentAt': sentAt?.millisecondsSinceEpoch, 'error': error, 'problems': problems};

  static StatsStatus decode(String? text) {
    if (text == null) return const StatsStatus();
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      final at = j['sentAt'] as int?;
      return StatsStatus(
        sentAt: at == null ? null : DateTime.fromMillisecondsSinceEpoch(at),
        error: j['error'] as String?,
        problems: Map<String, String>.from(j['problems'] as Map? ?? const {}),
      );
    } catch (_) {
      return const StatsStatus();
    }
  }
}

/// Builds one snapshot from the logins, keys and reactions it's given. No Riverpod, for tests.
class StatsCollector {
  StatsCollector({required this.readers, required this.fresh, required this.balances, DateTime Function()? clock})
    : _now = clock ?? DateTime.now;

  final Map<SocialService, StatsReader> readers;

  /// Renews a login's access token when it has to.
  final Future<SocialAccount> Function(SocialAccount account) fresh;
  final AiBalances balances;
  final DateTime Function() _now;

  /// [cachedX] is X's last report, sent again when X isn't asked this time ([readX] false).
  Future<StatsSnapshot> collect({
    required Map<SocialService, SocialAccount> accounts,
    required bool readX,
    PlatformReport? cachedX,
    Map<AiService, String> keys = const {},
    List<ReactionProject> projects = const [],
  }) async {
    final reports = <SocialPlatform, PlatformReport>{};
    final problems = <SocialService, String>{};
    await Future.wait([
      for (final MapEntry(key: service, value: account) in accounts.entries)
        if (service != SocialService.x || readX)
          () async {
            try {
              final ready = await fresh(account);
              reports.addAll(await readers[service]!.read(ready));
            } catch (e) {
              final failed = e is SocialException
                  ? PlatformReport.failed(e.message, needsReconnect: e.needsReconnect)
                  : failedReport(service.label, e);
              for (final p in service.platforms) {
                if (p != SocialPlatform.instagram || account.str('igId') != null) reports[p] = failed;
              }
              problems[service] = failed.error ?? 'Not read';
            }
          }(),
    ]);
    if (!readX && cachedX != null && accounts.containsKey(SocialService.x)) reports[SocialPlatform.x] = cachedX;
    final keyStates = keys.isEmpty ? const <KeyBalance>[] : await balances.read(keys);
    final now = _now();
    return StatsSnapshot(
      takenAt: now,
      tzOffsetMin: now.timeZoneOffset.inMinutes,
      platforms: reports,
      keys: keyStates,
      logins: [
        for (final MapEntry(key: service, value: a) in accounts.entries)
          LoginHealth(
            service: service,
            name: a.name,
            expiresAt: a.str('refreshToken') == null ? a.expiresAt : null,
            refreshable: a.str('refreshToken') != null,
            problem: problems[service] ?? _reconnectNote(service, reports),
          ),
      ],
      links: links(projects),
    );
  }

  static String? _reconnectNote(SocialService service, Map<SocialPlatform, PlatformReport> reports) {
    final asks = service.platforms.any((p) => reports[p]?.needsReconnect ?? false);
    return asks ? 'Reconnect in the app for every number (newer permissions).' : null;
  }

  /// Which reaction each post came from.
  static List<PostLink> links(List<ReactionProject> projects) => [
    for (final p in projects)
      for (final post in p.posts)
        if (SocialPlatform.values.asNameMap()[post.platform] case final platform?)
          PostLink(platform: platform, id: post.id, project: p.id, title: p.sourceTitle),
  ];
}

final statsSyncProvider = Provider<StatsSync>((ref) => StatsSync(ref));

final statsStatusProvider = NotifierProvider<StatsStatusNotifier, StatsStatus>(StatsStatusNotifier.new);

class StatsStatusNotifier extends Notifier<StatsStatus> {
  static const prefsKey = 'statsStatus';

  @override
  StatsStatus build() => StatsStatus.decode(ref.read(prefsProvider).getString(prefsKey));

  void set(StatsStatus next) {
    state = next;
    if (!next.sending) ref.read(prefsProvider).setString(prefsKey, jsonEncode(next.toJson()));
  }
}

/// Sends your channels' numbers to the dashboard: when the app opens or comes back (at most every
/// [every]), after a post, and when you tap Send now. X is read at most once a day.
class StatsSync {
  StatsSync(this._ref);

  final Ref _ref;
  static const every = Duration(hours: 3);
  static const xEvery = Duration(hours: 24);
  static const _sentKey = 'statsSentAt';
  static const _xAtKey = 'statsXAt';
  static const _xReportKey = 'statsXReport';
  Future<String?>? _running;

  SharedPreferences get _prefs => _ref.read(prefsProvider);

  bool get _allowed {
    final settings = _ref.read(settingsProvider);
    return settings.hasServer && _ref.read(featureFlagsProvider).on(AppFeature.statsSync);
  }

  /// Sends when the last send is older than [every].
  Future<void> syncIfDue() async {
    if (!_allowed) return;
    final last = _prefs.getInt(_sentKey);
    if (last != null && DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(last)) < every) return;
    await send();
  }

  /// Reads and sends now. Returns why it failed, or null.
  Future<String?> send() => _running ??= _send().whenComplete(() => _running = null);

  Future<String?> _send() async {
    if (!_allowed) return 'Sending numbers is switched off, or no server is set.';
    final status = _ref.read(statsStatusProvider.notifier);
    status.set(_ref.read(statsStatusProvider).copyWith(sending: true));
    try {
      final hub = _ref.read(socialHubProvider);
      final accounts = await hub.accounts();
      final flags = _ref.read(featureFlagsProvider);
      final lastX = _prefs.getInt(_xAtKey);
      final readX =
          flags.on(AppFeature.statsX) &&
          (lastX == null || DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(lastX)) >= xEvery);
      final cachedX = flags.on(AppFeature.statsX)
          ? PlatformReport.fromJson(_decode(_prefs.getString(_xReportKey)))
          : null;
      final keys = {
        for (final e in ((await _ref.read(aiKeysProvider.future)).entries))
          if (flags.usesAi(e.key)) e.key: e.value,
      };
      final library = await _ref.read(libraryProvider.future);
      final http = hub.clients[SocialService.meta]!.http;
      final collector = StatsCollector(
        readers: {
          SocialService.meta: MetaStats(http),
          SocialService.youtube: YouTubeStats(http),
          SocialService.tiktok: TikTokStats(http),
          SocialService.x: XStats(http),
        },
        fresh: hub.fresh,
        balances: AiBalances(
          Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)))..interceptors.add(JsonAnyContentType()),
        ),
      );
      final snapshot = await collector.collect(
        accounts: {
          for (final e in accounts.entries)
            if (e.key != SocialService.x || flags.on(AppFeature.statsX)) e.key: e.value,
        },
        readX: readX,
        cachedX: cachedX,
        keys: keys,
        projects: library.projects,
      );
      // Keep a private, filtered history for future briefs. A missing local
      // catalog or a disk failure must never break the regular dashboard sync.
      final home = Platform.environment['HOME'];
      if (Platform.isMacOS && home != null) {
        final ready = '$home/Documents/Ejeh Daily branding/04 Ready to Post';
        if (await Directory(ready).exists()) {
          try {
            await QueueCatalog(ready).cacheMetrics([
              for (final entry in snapshot.platforms.entries)
                if (entry.value.error == null && entry.key != SocialPlatform.tiktok)
                  for (final post in entry.value.posts)
                    {
                      'platform': entry.key.name,
                      'fetched': seconds(entry.value.fetchedAt ?? snapshot.takenAt),
                      'id': post.id,
                      'url': post.url,
                      'published': seconds(post.at),
                      'views': post.views,
                      'likes': post.likes,
                      'comments': post.comments,
                      'watch_sec': post.watchSec,
                      'duration_sec': post.durationSec,
                    },
            ]);
          } catch (_) {
            debugPrint('Could not update the local video performance history.');
          }
        }
      }
      await _ref.read(downloadApiProvider).sendStats(snapshot.toJson());
      final now = DateTime.now();
      await _prefs.setInt(_sentKey, now.millisecondsSinceEpoch);
      final x = snapshot.platforms[SocialPlatform.x];
      if (readX && x != null) {
        await _prefs.setInt(_xAtKey, now.millisecondsSinceEpoch);
        await _prefs.setString(_xReportKey, jsonEncode(x.toJson()));
      }
      status.set(StatsStatus(sentAt: now, problems: problemsOf(snapshot)));
      _ref.invalidate(socialAccountsProvider); // refreshed tokens were saved
      return null;
    } catch (e) {
      final why = e is SocialException ? e.message : '$e';
      debugPrint('channel numbers not sent: $why');
      status.set(_ref.read(statsStatusProvider).copyWith(sending: false, error: why));
      return why;
    }
  }

  static Object? _decode(String? text) {
    if (text == null) return null;
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// Platform -> the first thing it couldn't read, for Settings.
  static Map<String, String> problemsOf(StatsSnapshot s) => {
    for (final e in s.platforms.entries)
      if (e.value.error != null)
        e.key.label: e.value.error!
      else if (e.value.notes.isNotEmpty)
        e.key.label: e.value.notes.first,
  };
}
