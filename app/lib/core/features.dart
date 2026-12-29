import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ai/ai_services.dart';
import 'providers.dart';
import 'social/social_models.dart';
import 'stats/stats_sync.dart';

/// The server the app asks for its feature switches when none is set in Settings, so a fresh
/// install already hides what the admin dashboard switched off.
const kDefaultServerUrl = String.fromEnvironment(
  'RS_SERVER_URL',
  defaultValue: 'https://reaction-studio-5gia.onrender.com',
);

/// The features the admin dashboard can switch off. The server has the same keys
/// (server/app/features.py). Every feature is on until the dashboard says otherwise.
enum AppFeature {
  sourceDownload('source.download'),
  sourceText('source.text'),
  sourcePhotos('source.photos'),
  sourceFiles('source.files'),
  sourceScreen('source.screen'),
  teleprompter('studio.teleprompter'),
  editAutoCut('edit.autocut'),
  editClipper('edit.clipper'),
  editSounds('edit.sounds'),
  editEffects('edit.effects'),
  editCover('edit.cover'),
  editLayout('edit.layout'),
  editVideo('edit.video'),
  editCaptions('edit.captions'),
  editText('edit.text'),
  editMedia('edit.media'),
  editZoom('edit.zoom'),
  editAdjust('edit.adjust'),
  editBackground('edit.background'),
  editAudio('edit.audio'),
  postInstagram('post.instagram'),
  postFacebook('post.facebook'),
  postYouTube('post.youtube'),
  postX('post.x'),
  postTikTok('post.tiktok'),
  postCovers('post.covers'),
  queueEnabled('queue.enabled'),
  queueSchedule('queue.schedule'),
  queueCalendar('queue.calendar'),
  queueArchive('queue.archive'),
  aiElevenLabs('ai.elevenlabs'),
  aiFal('ai.fal'),
  aiClaude('ai.claude'),
  aiHeyGen('ai.heygen'),
  aiAcrCloud('ai.acrcloud'),
  statsSync('stats.sync'),
  statsX('stats.x');

  const AppFeature(this.key);

  final String key;

  static AppFeature posting(SocialPlatform platform) => switch (platform) {
    SocialPlatform.instagram => postInstagram,
    SocialPlatform.facebook => postFacebook,
    SocialPlatform.youtube => postYouTube,
    SocialPlatform.x => postX,
    SocialPlatform.tiktok => postTikTok,
  };

  static AppFeature ai(AiService service) => switch (service) {
    AiService.elevenLabs => aiElevenLabs,
    AiService.fal => aiFal,
    AiService.claude => aiClaude,
    AiService.heyGen => aiHeyGen,
    AiService.acrCloud => aiAcrCloud,
  };
}

/// Which features are on. A feature the server didn't mention is on.
class FeatureFlags {
  const FeatureFlags([this.values = const {}]);

  final Map<String, bool> values;

  bool on(AppFeature feature) => values[feature.key] ?? true;

  bool posts(SocialPlatform platform) => on(AppFeature.posting(platform));

  bool usesAi(AiService service) => on(AppFeature.ai(service));

  /// The `features` map of the server's /v1/features reply.
  static FeatureFlags fromJson(Object? json) {
    if (json is! Map) return const FeatureFlags();
    return FeatureFlags({
      for (final e in json.entries)
        if (e.value is bool) '${e.key}': e.value as bool,
    });
  }

  static FeatureFlags decode(String? text) {
    if (text == null || text.isEmpty) return const FeatureFlags();
    try {
      return fromJson(jsonDecode(text));
    } on FormatException {
      return const FeatureFlags();
    }
  }

  String encode() => jsonEncode(values);
}

/// Asks a server for its switches.
typedef FeatureFetch = Future<FeatureFlags> Function(String serverUrl);

Future<FeatureFlags> fetchFeatures(String serverUrl, {Dio? dio}) async {
  var base = serverUrl.trim();
  if (!base.startsWith('http://') && !base.startsWith('https://')) base = 'http://$base';
  while (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  // A free server may take most of a minute to wake up.
  final client =
      dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(seconds: 70)));
  final r = await client.get<Map<String, dynamic>>('$base/v1/features');
  return FeatureFlags.fromJson(r.data?['features']);
}

final featureFetchProvider = Provider<FeatureFetch>((ref) => fetchFeatures);

final featureFlagsProvider = NotifierProvider<FeatureFlagsNotifier, FeatureFlags>(FeatureFlagsNotifier.new);

class FeatureFlagsNotifier extends Notifier<FeatureFlags> {
  static const _prefsKey = 'featureFlags';
  Future<void>? _refreshing;

  /// The switches seen last, until the server answers.
  @override
  FeatureFlags build() => FeatureFlags.decode(ref.read(prefsProvider).getString(_prefsKey));

  /// Asks the server for the current switches. Keeps the last ones when it can't answer, so a
  /// switched-off feature doesn't come back while the server is asleep or the phone offline.
  Future<void> refresh() => _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

  Future<void> _refresh() async {
    final settings = ref.read(settingsProvider);
    final server = settings.hasServer ? settings.serverUrl : kDefaultServerUrl;
    try {
      final flags = await ref.read(featureFetchProvider)(server);
      state = flags;
      await ref.read(prefsProvider).setString(_prefsKey, flags.encode());
    } catch (e) {
      debugPrint('feature switches not refreshed: $e');
    }
  }
}

/// Counts what the app did, for the admin dashboard. Never waits and never fails: a count that
/// doesn't arrive is fine.
final usageReporterProvider = Provider<UsageReporter>((ref) => UsageReporter(ref));

class UsageReporter {
  UsageReporter(this._ref);

  final Ref _ref;

  void report(String kind, {String? platform, bool ok = true, String? detail}) {
    if (!_ref.read(settingsProvider).hasServer) return;
    _ref
        .read(downloadApiProvider)
        .reportEvent(kind, platform: platform, ok: ok, detail: detail)
        .catchError((Object e) => debugPrint('usage not reported: $e'));
  }
}

/// Refreshes the switches when the app starts and whenever it comes back to the front, then sends
/// your channels' numbers to the dashboard when they're due.
class FeatureRefresher extends ConsumerStatefulWidget {
  const FeatureRefresher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<FeatureRefresher> createState() => _FeatureRefresherState();
}

class _FeatureRefresherState extends ConsumerState<FeatureRefresher> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _refresh();
  }

  void _refresh() => ref
      .read(featureFlagsProvider.notifier)
      .refresh()
      .then((_) => ref.read(statsSyncProvider).syncIfDue())
      .catchError((Object e) => debugPrint('channel numbers not sent: $e'));

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
