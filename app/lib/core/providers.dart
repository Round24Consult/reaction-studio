import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:screen_mirror/screen_mirror.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models/reaction_project.dart';
import 'models/source_item.dart';
import 'services/app_paths.dart';
import 'services/device_engine.dart';
import 'services/download_api.dart';
import 'services/hybrid_downloader.dart';
import 'services/library_store.dart';
import 'services/media_import.dart';
import 'services/settings_store.dart';
import 'social/meta_client.dart';
import 'social/oauth.dart';
import 'social/social_hub.dart';
import 'social/social_models.dart';
import 'social/tiktok_client.dart';
import 'social/x_client.dart';
import 'social/youtube_client.dart';

/// Overridden in main() once the documents folder is known.
final appPathsProvider = Provider<AppPaths>((ref) => throw UnimplementedError('appPathsProvider'));

/// Overridden in main().
final prefsProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('prefsProvider'),
);

final composerProvider = Provider<ReactionComposer>((ref) => ReactionComposer.instance);

final screenMirrorProvider = Provider<ScreenMirror>((ref) => ScreenMirror.instance);

/// Macs allowed to mirror their screen without asking again.
final trustedMacsProvider = Provider<TrustedMacs>((ref) => TrustedMacs(ref.watch(prefsProvider)));

class TrustedMacs {
  TrustedMacs(this._prefs);

  final SharedPreferences _prefs;
  static const _key = 'mirrorTrustedMacs';

  List<String> get names => _prefs.getStringList(_key) ?? const [];

  Future<void> add(String name) async {
    if (names.contains(name)) return;
    await _prefs.setStringList(_key, [...names, name]);
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => AppSettings.read(ref.read(prefsProvider));

  Future<void> update(AppSettings next) async {
    state = next;
    await next.write(ref.read(prefsProvider));
  }
}

final downloadApiProvider = Provider<DownloadApi>((ref) {
  final s = ref.watch(settingsProvider);
  return DownloadApi(baseUrl: s.serverUrl, token: s.token);
});

final deviceEngineProvider = Provider<DeviceEngine>((ref) => DeviceEngine());

/// Posting to Instagram, Facebook, YouTube, X and TikTok.
final socialHubProvider = Provider<SocialHub>((ref) {
  final server = ref.watch(downloadApiProvider);
  // Uploads can take minutes: no send timeout, a generous wait for each answer.
  final http = Dio(
    BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(minutes: 5)),
  );
  const webAuth = WebAuth();
  return SocialHub(
    clients: {
      SocialService.meta: MetaClient(http: http, webAuth: webAuth, server: server),
      SocialService.youtube: YouTubeClient(http: http, webAuth: webAuth, server: server),
      SocialService.x: XClient(http: http, webAuth: webAuth, server: server),
      SocialService.tiktok: TikTokClient(http: http, webAuth: webAuth, server: server),
    },
    store: SocialTokenStore(),
    server: server,
  );
});

/// Connected accounts (invalidate after connecting or disconnecting).
final socialAccountsProvider = FutureProvider<Map<SocialService, SocialAccount>>(
  (ref) => ref.watch(socialHubProvider).accounts(),
);

final hybridDownloaderProvider = Provider<HybridDownloader>((ref) {
  final s = ref.watch(settingsProvider);
  return HybridDownloader(
    device: ref.watch(deviceEngineProvider),
    server: ref.watch(downloadApiProvider),
    useDevice: s.downloadOnDevice,
    hasServer: s.hasServer,
  );
});

final importerProvider = Provider<MediaImporter>(
  (ref) => MediaImporter(ref.watch(appPathsProvider), ref.watch(composerProvider)),
);

final libraryStoreProvider = Provider<LibraryStore>(
  (ref) => LibraryStore(ref.watch(appPathsProvider)),
);

final libraryProvider = AsyncNotifierProvider<LibraryNotifier, LibraryData>(LibraryNotifier.new);

class LibraryNotifier extends AsyncNotifier<LibraryData> {
  LibraryStore get _store => ref.read(libraryStoreProvider);
  AppPaths get _paths => ref.read(appPathsProvider);

  @override
  Future<LibraryData> build() => _store.load();

  Future<LibraryData> _current() async => state.value ?? await future;

  Future<void> _commit(LibraryData next) async {
    state = AsyncData(next);
    await _store.save(next);
  }

  Future<void> addSource(SourceItem item) async {
    final cur = await _current();
    await _commit(cur.copyWith(sources: [item, ...cur.sources]));
  }

  /// Deletes a source unless a reaction still uses it. Returns false if it is in use.
  Future<bool> removeSource(String id) async {
    final cur = await _current();
    if (cur.projects.any((p) => p.sourceId == id)) return false;
    final item = cur.source(id);
    if (item != null) {
      await _deleteQuietly(_paths.abs(item.file));
      if (item.thumbFile != null) await _deleteQuietly(_paths.abs(item.thumbFile!));
    }
    await _commit(cur.copyWith(sources: cur.sources.where((s) => s.id != id).toList()));
    return true;
  }

  Future<void> upsertProject(ReactionProject project) async {
    final cur = await _current();
    final exists = cur.projects.any((p) => p.id == project.id);
    final projects = exists
        ? [for (final p in cur.projects) p.id == project.id ? project : p]
        : [project, ...cur.projects];
    await _commit(cur.copyWith(projects: projects));
  }

  Future<void> removeProject(String id) async {
    final cur = await _current();
    final dir = Directory(_paths.projectDir(id));
    if (await dir.exists()) await dir.delete(recursive: true);
    await _commit(cur.copyWith(projects: cur.projects.where((p) => p.id != id).toList()));
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already gone.
    }
  }
}
