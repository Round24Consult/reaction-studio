/// Public ids for each platform, from the server's /v1/social/config (the secrets stay there).
class SocialConfig {
  const SocialConfig({
    required this.redirectUri,
    this.metaAppId,
    this.metaConfigId,
    this.xClientId,
    this.googleIosClientId,
    this.googleDesktopClientId,
    this.youtubeDesktop = false,
    this.tiktokClientKey,
    this.meta = false,
    this.youtube = false,
    this.x = false,
    this.tiktok = false,
  });

  /// The server's https page that hands login answers back to the app (rv24://oauth).
  final String redirectUri;
  final String? metaAppId;

  /// Facebook Login for Business configuration (it lists the permissions), when set.
  final String? metaConfigId;
  final String? xClientId;
  final String? googleIosClientId;
  final String? googleDesktopClientId;
  final bool youtubeDesktop;
  final String? tiktokClientKey;
  final bool meta;
  final bool youtube;
  final bool x;
  final bool tiktok;

  static const appScheme = 'rv24';

  factory SocialConfig.fromJson(Map<String, dynamic> j) => SocialConfig(
    redirectUri: j['redirect_uri'] as String? ?? '',
    metaAppId: j['meta_app_id'] as String?,
    metaConfigId: j['meta_config_id'] as String?,
    xClientId: j['x_client_id'] as String?,
    googleIosClientId: j['google_ios_client_id'] as String?,
    googleDesktopClientId: j['google_desktop_client_id'] as String?,
    youtubeDesktop: j['youtube_desktop'] as bool? ?? false,
    tiktokClientKey: j['tiktok_client_key'] as String?,
    meta: j['meta'] as bool? ?? false,
    youtube: j['youtube'] as bool? ?? false,
    x: j['x'] as bool? ?? false,
    tiktok: j['tiktok'] as bool? ?? false,
  );
}
