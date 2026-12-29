import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/features.dart';
import '../../core/providers.dart';
import '../../core/social/social_config.dart';
import '../../core/social/social_models.dart';
import '../../core/stats/stats_sync.dart';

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
  bool _tiktokStats = false;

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
    SocialService.youtube => Platform.isMacOS ? (_config?.youtubeDesktop ?? false) : (_config?.youtube ?? false),
    SocialService.x => _config?.x ?? false,
    SocialService.tiktok => _config?.tiktok ?? false,
  };

  Future<void> _connect(SocialService service) async {
    setState(() => _busy = service);
    try {
      final account = await ref.read(socialHubProvider).connect(
        service,
        choosePage: _choosePage,
        tiktokStats: _tiktokStats && ref.read(featureFlagsProvider).on(AppFeature.statsSync),
      );
      _snack('Connected ${account.name}.');
    } on SocialException catch (e) {
      _snack(e.message);
    } finally {
      ref.invalidate(socialAccountsProvider);
      ref.invalidate(socialConnectionsProvider);
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _sendNow() async {
    final why = await ref.read(statsSyncProvider).send();
    _snack(why == null ? 'Sent. Open your server\'s /admin page to see them.' : 'Not sent: $why');
  }

  static String _ago(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 2) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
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
    final connections = ref.watch(socialConnectionsProvider).value ?? const <SocialAccount>[];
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
        for (final account in connections)
          ListTile(
            title: Text(account.name), subtitle: Text(account.service.label),
            trailing: IconButton(tooltip: 'Disconnect this account', icon: const Icon(Icons.link_off),
              onPressed: () async {
                await ref.read(socialHubProvider).store.removeConnection(account.connectionId);
                ref.invalidate(socialAccountsProvider); ref.invalidate(socialConnectionsProvider);
              }),
          ),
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
                : FilledButton.tonal(
                    onPressed: hasServer && _ready(service) && _busy == null ? () => _connect(service) : null,
                    child: Text(connections.any((a)=>a.service == service) ? 'Add / reconnect account' : 'Connect'),
                  ),
          ),
        if (features.posts(SocialPlatform.tiktok) && _ready(SocialService.tiktok) && features.on(AppFeature.statsSync))
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Request TikTok analytics when connecting'),
            subtitle: const Text('Optional. Leave off for draft uploads. If TikTok shows a scope error, retry with this off.'),
            value: _tiktokStats,
            onChanged: _busy == null ? (value) => setState(() => _tiktokStats = value ?? false) : null,
          ),
        if (features.posts(SocialPlatform.tiktok) && (accounts[SocialService.tiktok] != null || _ready(SocialService.tiktok)))
          const Text(
            'TikTok: videos arrive in your TikTok inbox as drafts until TikTok approves this app for direct posting.',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        if (hasServer && features.on(AppFeature.statsSync) && accounts.isNotEmpty) ..._dashboard(),
      ],
    );
  }

  /// When your channels' numbers last went to the dashboard, and what a login couldn't read.
  List<Widget> _dashboard() {
    final status = ref.watch(statsStatusProvider);
    final sent = status.sentAt;
    return [
      const Divider(height: 24),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.insights_outlined),
        title: const Text('Numbers for your dashboard'),
        subtitle: Text(
          [
            if (sent == null) 'Not sent yet.' else 'Sent ${_ago(sent)}.',
            if (status.error != null) 'Last try failed: ${status.error}',
            'Views, likes, followers and comments go to your server\'s /admin page every few hours.',
          ].join(' '),
          style: const TextStyle(fontSize: 12),
        ),
        trailing: status.sending
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
            : TextButton(onPressed: _sendNow, child: const Text('Send now')),
      ),
      for (final MapEntry(key: platform, value: problem) in status.problems.entries)
        Padding(
          padding: const EdgeInsets.only(left: 40, bottom: 4),
          child: Text('$platform: $problem', style: const TextStyle(color: Colors.white54, fontSize: 12)),
        ),
    ];
  }

  static IconData _icon(SocialService s) => switch (s) {
    SocialService.meta => Icons.camera_alt_outlined,
    SocialService.youtube => Icons.smart_display_outlined,
    SocialService.x => Icons.alternate_email,
    SocialService.tiktok => Icons.music_note_outlined,
  };
}
