import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/features.dart';
import '../../core/providers.dart';
import '../../core/social/social_config.dart';
import '../../core/social/social_models.dart';

/// Settings: connect the accounts the Publish button posts to.
class SocialAccountsSection extends ConsumerStatefulWidget {
  const SocialAccountsSection({super.key});

  @override
  ConsumerState<SocialAccountsSection> createState() => _SocialAccountsSectionState();
}

class _SocialAccountsSectionState extends ConsumerState<SocialAccountsSection> {
  SocialConfig? _config;
  String? _configError;
  SocialService? _busy;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    if (!ref.read(settingsProvider).hasServer) return;
    try {
      final config = await ref.read(socialHubProvider).config(reload: true);
      if (mounted) setState(() => _config = config);
    } on SocialException catch (e) {
      if (mounted) setState(() => _configError = e.message);
    }
  }

  bool _ready(SocialService s) => switch (s) {
    SocialService.meta => _config?.meta ?? false,
    SocialService.youtube => _config?.youtube ?? false,
    SocialService.x => _config?.x ?? false,
    SocialService.tiktok => _config?.tiktok ?? false,
  };

  Future<void> _connect(SocialService service) async {
    setState(() => _busy = service);
    try {
      final account = await ref.read(socialHubProvider).connect(service, choosePage: _choosePage);
      _snack('Connected ${account.name}.');
    } on SocialException catch (e) {
      _snack(e.message);
    } finally {
      ref.invalidate(socialAccountsProvider);
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _disconnect(SocialService service) async {
    await ref.read(socialHubProvider).disconnect(service);
    ref.invalidate(socialAccountsProvider);
  }

  Future<int?> _choosePage(List<String> names) => showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Post to which Facebook Page?'),
      children: [
        for (var i = 0; i < names.length; i++)
          SimpleDialogOption(onPressed: () => Navigator.pop(context, i), child: Text(names[i])),
      ],
    ),
  );

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final hasServer = ref.watch(settingsProvider).hasServer;
    final accounts = ref.watch(socialAccountsProvider).value ?? const {};
    final features = ref.watch(featureFlagsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Accounts for posting', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(
          hasServer
              ? 'Connect once. After an export, tap Publish to post to any of them at the same time.'
              : 'Add your server above first: it finishes the logins.',
          style: const TextStyle(color: Colors.white60, fontSize: 13),
        ),
        if (_configError != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_configError!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12)),
          ),
        const SizedBox(height: 6),
        // A login is offered while any platform it posts to is switched on in the dashboard.
        for (final service in SocialService.values.where(
          (s) => SocialPlatform.values.any((p) => p.service == s && features.posts(p)),
        ))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(_icon(service)),
            title: Text(service.label),
            subtitle: Text(
              accounts[service]?.name ??
                  (!hasServer || _config == null
                      ? 'Not connected'
                      : _ready(service)
                      ? 'Not connected'
                      : 'Not set up on your server yet'),
              style: const TextStyle(fontSize: 12),
            ),
            trailing: _busy == service
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                : accounts[service] != null
                ? TextButton(onPressed: () => _disconnect(service), child: const Text('Disconnect'))
                : FilledButton.tonal(
                    onPressed: hasServer && _ready(service) && _busy == null ? () => _connect(service) : null,
                    child: const Text('Connect'),
                  ),
          ),
        if (features.posts(SocialPlatform.tiktok) && (accounts[SocialService.tiktok] != null || _ready(SocialService.tiktok)))
          const Text(
            'TikTok: videos arrive in your TikTok inbox as drafts until TikTok approves this app for direct posting.',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
      ],
    );
  }

  static IconData _icon(SocialService s) => switch (s) {
    SocialService.meta => Icons.camera_alt_outlined,
    SocialService.youtube => Icons.smart_display_outlined,
    SocialService.x => Icons.alternate_email,
    SocialService.tiktok => Icons.music_note_outlined,
  };
}
