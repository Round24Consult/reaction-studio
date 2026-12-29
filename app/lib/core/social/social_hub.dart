import 'dart:async';

import '../services/download_api.dart';
import 'cover_upload.dart';
import 'oauth.dart';
import 'social_client.dart';
import 'social_config.dart';
import 'social_models.dart';
import 'tiktok_client.dart';

enum PublishState { waiting, uploading, processing, done, failed }

class PublishStatus {
  const PublishStatus(this.state, {this.progress = 0, this.outcome, this.error, this.needsReconnect = false});

  final PublishState state;

  /// 0..1 while uploading.
  final double progress;
  final PublishOutcome? outcome;
  final String? error;
  final bool needsReconnect;
}

/// Connects accounts and posts one video to several platforms at once.
class SocialHub {
  SocialHub({
    required this.clients,
    required this.store,
    required this.server,
    this.keepAwakeEvery = const Duration(minutes: 4),
  });

  /// While a login is open, the server is pinged this often. A free host (Render) sleeps after
  /// 15 idle minutes, and the platform's redirect back to the app goes through the server.
  final Duration keepAwakeEvery;

  final Map<SocialService, SocialClient> clients;
  final SocialTokenStore store;
  final DownloadApi server;

  SocialConfig? _config;

  /// Which platforms your server is set up for, and their public ids.
  Future<SocialConfig> config({bool reload = false}) async {
    if (_config != null && !reload) return _config!;
    try {
      return _config = SocialConfig.fromJson(await server.socialConfig());
    } on DownloadApiException catch (e) {
      throw SocialException('Your server is needed for logins: ${e.message}');
    }
  }

  Future<Map<SocialService, SocialAccount>> accounts() => store.readAll();

  Future<SocialAccount> connect(SocialService service, {ChoosePage? choosePage, bool tiktokStats = false}) async {
    final keepAwake = Timer.periodic(keepAwakeEvery, (_) => server.health().ignore());
    try {
      final client = clients[service]!;
      final settings = await config(reload: true);
      final account = client is TikTokClient
          ? await client.connect(settings, includeStats: tiktokStats)
          : await client.connect(settings, choosePage: choosePage);
      await store.save(account);
      return account;
    } on SocialException {
      rethrow;
    } on DownloadApiException catch (e) {
      throw SocialException('${service.label}: your server could not finish the login: ${e.message}');
    } catch (e) {
      throw SocialException('${service.label}: $e');
    } finally {
      keepAwake.cancel();
    }
  }

  Future<void> disconnect(SocialService service) => store.delete(service);

  /// [account] with a working access token, refreshed and saved if it had to be.
  Future<SocialAccount> fresh(SocialAccount account) async {
    final updated = await clients[account.service]!.fresh(account, await config());
    if (!identical(updated, account)) await store.save(updated);
    return updated;
  }

  /// Posts [request] to every platform in [platforms] at the same time. Each platform reports
  /// through [onUpdate]; one failing does not stop the others.
  Future<Map<SocialPlatform, PublishStatus>> publish(
    List<SocialPlatform> platforms,
    PublishRequest request,
    void Function(SocialPlatform platform, PublishStatus status) onUpdate,
  ) async {
    final accounts = await store.readAll();
    final results = <SocialPlatform, PublishStatus>{};
    for (final p in platforms) {
      onUpdate(p, const PublishStatus(PublishState.waiting));
    }
    // Refresh each login once, even when it posts to two platforms (Meta).
    final fresh = <SocialService, Future<SocialAccount>>{};
    Future<SocialAccount> freshAccount(SocialService service) => fresh.putIfAbsent(service, () async {
      final account = accounts[service];
      if (account == null) throw SocialException('Connect ${service.label} in Settings first.', needsReconnect: true);
      return this.fresh(account);
    });

    await Future.wait([
      for (final platform in platforms)
        () async {
          void report(PublishStatus s) {
            results[platform] = s;
            onUpdate(platform, s);
          }

          try {
            final account = await freshAccount(platform.service);
            report(const PublishStatus(PublishState.uploading));
            final outcome = await clients[platform.service]!.publishWithCover(platform, account, request, (progress) {
              report(
                progress >= 0.999
                    ? const PublishStatus(PublishState.processing, progress: 1)
                    : PublishStatus(PublishState.uploading, progress: progress),
              );
            });
            report(PublishStatus(PublishState.done, progress: 1, outcome: outcome));
          } on SocialException catch (e) {
            report(PublishStatus(PublishState.failed, error: e.message, needsReconnect: e.needsReconnect));
          } catch (e) {
            report(PublishStatus(PublishState.failed, error: '${platform.label}: $e'));
          }
        }(),
    ]);
    return results;
  }
}
