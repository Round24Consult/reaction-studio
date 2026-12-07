import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/providers.dart';
import '../../core/social/social_client.dart';
import '../../core/social/social_hub.dart';
import '../../core/social/social_models.dart';
import '../common/format.dart';

/// Opens the sheet that posts [path] to the platforms you pick.
Future<void> showPublishSheet(BuildContext context, {required String path, required String title}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => PublishSheet(path: path, title: title),
    );

class PublishSheet extends ConsumerStatefulWidget {
  const PublishSheet({super.key, required this.path, required this.title});

  final String path;
  final String title;

  @override
  ConsumerState<PublishSheet> createState() => _PublishSheetState();
}

class _PublishSheetState extends ConsumerState<PublishSheet> {
  final _caption = TextEditingController();
  final _ytTitle = TextEditingController();
  VideoFacts? _facts;
  String? _error;
  final Set<SocialPlatform> _selected = {};
  String _privacy = 'public';
  bool _posting = false;
  bool _done = false;
  final Map<SocialPlatform, PublishStatus> _status = {};

  @override
  void initState() {
    super.initState();
    _ytTitle.text = widget.title;
    _load();
  }

  Future<void> _load() async {
    try {
      final info = await ref.read(composerProvider).probe(widget.path);
      final bytes = await File(widget.path).length();
      final accounts = await ref.read(socialAccountsProvider.future);
      final facts = VideoFacts(width: info.width, height: info.height, durationSec: info.durationSec, bytes: bytes);
      if (!mounted) return;
      setState(() {
        _facts = facts;
        // Start with every connected platform that can take this video.
        for (final p in SocialPlatform.values) {
          if ((accounts[p.service]?.covers(p) ?? false) && planFor(p, facts).ok) _selected.add(p);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not read this video: $e');
    }
  }

  @override
  void dispose() {
    _caption.dispose();
    _ytTitle.dispose();
    if (_posting) WakelockPlus.disable();
    super.dispose();
  }

  Future<void> _post() async {
    final facts = _facts;
    if (facts == null || _selected.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _posting = true;
      _status.clear();
    });
    await WakelockPlus.enable();
    final request = PublishRequest(
      path: widget.path,
      facts: facts,
      caption: _caption.text.trim(),
      title: _ytTitle.text.trim(),
      youtubePrivacy: _privacy,
    );
    final order = SocialPlatform.values.where(_selected.contains).toList();
    await ref.read(socialHubProvider).publish(order, request, (platform, status) {
      if (mounted) setState(() => _status[platform] = status);
    });
    await WakelockPlus.disable();
    if (mounted) {
      setState(() {
        _posting = false;
        _done = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(socialAccountsProvider).value ?? const {};
    final facts = _facts;
    return PopScope(
      canPop: !_posting,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Publish', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              if (facts != null)
                Text(
                  '${facts.vertical ? 'Vertical' : 'Horizontal'} · ${formatDuration(facts.durationSec)} · '
                  '${(facts.bytes / 1e6).toStringAsFixed(0)} MB',
                  style: const TextStyle(color: Colors.white60),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              const SizedBox(height: 12),
              if (facts == null && _error == null) const Center(child: CircularProgressIndicator()),
              if (facts != null && (_posting || _done)) ..._progress(),
              if (facts != null && !_posting && !_done) ..._form(facts, accounts),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _form(VideoFacts facts, Map<SocialService, SocialAccount> accounts) {
    final anyConnected = accounts.isNotEmpty;
    return [
      TextField(
        controller: _caption,
        minLines: 2,
        maxLines: 6,
        maxLength: 2200,
        decoration: const InputDecoration(
          labelText: 'Caption',
          hintText: 'What is this about? #hashtags',
          border: OutlineInputBorder(),
        ),
      ),
      for (final platform in SocialPlatform.values) _platformTile(platform, facts, accounts),
      if (_selected.contains(SocialPlatform.youtube)) ...[
        const SizedBox(height: 8),
        TextField(
          controller: _ytTitle,
          maxLength: 100,
          decoration: const InputDecoration(labelText: 'YouTube title', border: OutlineInputBorder()),
        ),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'public', label: Text('Public')),
            ButtonSegment(value: 'unlisted', label: Text('Unlisted')),
            ButtonSegment(value: 'private', label: Text('Private')),
          ],
          selected: {_privacy},
          onSelectionChanged: (v) => setState(() => _privacy = v.first),
        ),
      ],
      if (!anyConnected)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: TextButton.icon(
            onPressed: () {
              Navigator.pop(context);
              context.push('/settings');
            },
            icon: const Icon(Icons.link),
            label: const Text('Connect your accounts in Settings'),
          ),
        ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _selected.isEmpty ? null : _post,
        icon: const Icon(Icons.send),
        label: Text(_selected.isEmpty ? 'Pick where to post' : 'Post to ${_selected.length}'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
      ),
      const SizedBox(height: 6),
      const Text(
        'Keep the app open while it uploads.',
        style: TextStyle(color: Colors.white54, fontSize: 12),
      ),
    ];
  }

  Widget _platformTile(SocialPlatform platform, VideoFacts facts, Map<SocialService, SocialAccount> accounts) {
    final account = accounts[platform.service];
    final plan = planFor(platform, facts);
    final connected = account?.covers(platform) ?? false;
    final String subtitle;
    if (!connected) {
      subtitle = account != null && platform == SocialPlatform.instagram
          ? 'Link an Instagram professional account to your Facebook Page'
          : 'Connect in Settings';
    } else if (!plan.ok) {
      subtitle = plan.problem!;
    } else {
      subtitle = '${_kindLabel(platform, plan.kind)} · ${account!.name}';
    }
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      value: _selected.contains(platform),
      onChanged: connected && plan.ok
          ? (v) => setState(() => v == true ? _selected.add(platform) : _selected.remove(platform))
          : null,
      title: Text(platform.label),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
    );
  }

  static String _kindLabel(SocialPlatform platform, String kind) => switch (platform) {
    SocialPlatform.tiktok => 'Draft in your TikTok inbox',
    SocialPlatform.facebook => kind == 'Reel' ? 'Page Reel' : 'Page video',
    SocialPlatform.youtube => kind == 'Short' ? 'YouTube Short' : 'YouTube video',
    _ => kind,
  };

  List<Widget> _progress() => [
    for (final platform in SocialPlatform.values.where(_selected.contains)) _progressRow(platform),
    const SizedBox(height: 12),
    if (_done)
      FilledButton(
        onPressed: () => Navigator.pop(context),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
        child: const Text('Done'),
      ),
  ];

  Widget _progressRow(SocialPlatform platform) {
    final status = _status[platform] ?? const PublishStatus(PublishState.waiting);
    final Widget trailing;
    String detail;
    switch (status.state) {
      case PublishState.waiting:
        trailing = const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2));
        detail = 'Waiting';
      case PublishState.uploading:
        trailing = Text('${(status.progress * 100).round()}%');
        detail = 'Uploading';
      case PublishState.processing:
        trailing = const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2));
        detail = 'Processing';
      case PublishState.done:
        final url = status.outcome?.url;
        trailing = url == null
            ? const Icon(Icons.check_circle, color: Colors.greenAccent)
            : TextButton(
                onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
                child: const Text('Open'),
              );
        detail = status.outcome?.note ?? 'Posted';
      case PublishState.failed:
        trailing = Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error);
        detail = '${status.error ?? 'Failed'}${status.needsReconnect ? ' Reconnect it in Settings.' : ''}';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(platform.label, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              trailing,
            ],
          ),
          if (status.state == PublishState.uploading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: LinearProgressIndicator(value: status.progress),
            ),
          Text(
            detail,
            style: TextStyle(
              fontSize: 12,
              color: status.state == PublishState.failed ? Theme.of(context).colorScheme.error : Colors.white60,
            ),
          ),
        ],
      ),
    );
  }
}
