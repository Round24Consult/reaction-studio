import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/ai/acrcloud_client.dart';
import '../../core/ai/ai_errors.dart';
import '../../core/ai/ai_providers.dart';
import '../../core/ai/ai_services.dart';
import '../../core/ai/post_writer.dart';
import '../../core/features.dart';
import '../../core/models/reaction_project.dart';
import '../../core/providers.dart';
import '../../core/social/social_client.dart';
import '../../core/social/social_hub.dart';
import '../../core/social/social_models.dart';
import '../../core/social/x_client.dart';
import '../../core/stats/stats_sync.dart';
import '../common/format.dart';
import '../settings/ai_services_section.dart';

/// Opens the sheet that posts [path] to the platforms you pick.
/// [transcript]: what you said in the take, for writing the post (empty: listen to the video).
Future<void> showPublishSheet(
  BuildContext context, {
  required String path,
  required String title,
  String transcript = '',
  String? coverPath,
  int? coverAtMs,
  String? projectId,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) =>
      PublishSheet(
        path: path,
        title: title,
        transcript: transcript,
        coverPath: coverPath,
        coverAtMs: coverAtMs,
        projectId: projectId,
      ),
);

class PublishSheet extends ConsumerStatefulWidget {
  const PublishSheet({
    super.key,
    required this.path,
    required this.title,
    this.transcript = '',
    this.coverPath,
    this.coverAtMs,
    this.projectId,
  });

  final String path;
  final String title;
  final String transcript;
  final String? coverPath;
  final int? coverAtMs;

  /// The reaction this video came from: its posts are remembered there for the dashboard.
  final String? projectId;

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
  bool _writing = false;
  bool _checkingMusic = false;

  /// Listens to 10 s pieces of the video with ACRCloud and lists the known songs it hears.
  Future<void> _checkMusic() async {
    final stored = await requireAiKey(context, ref, AiService.acrCloud, feature: 'Checking for copyrighted music');
    if (stored == null || !mounted) return;
    final creds = AcrCredentials.parse(stored);
    final facts = _facts;
    if (creds == null || facts == null) {
      _snack('Add your ACRCloud host, access key and secret in Settings → AI services.');
      return;
    }
    setState(() => _checkingMusic = true);
    final composer = ref.read(composerProvider);
    final acr = ref.read(acrCloudProvider);
    final dir = await Directory.systemTemp.createTemp('music-check');
    final found = <String, MusicMatch>{};
    var checked = 0;
    try {
      // A piece every 20 s, at most 8: enough to catch a song without spending many checks.
      final length = facts.durationSec;
      final starts = [for (var t = math.min(3.0, length / 3); t < length - 2 && checked < 8; t += 20) t];
      for (final start in starts.take(8)) {
        final sample = '${dir.path}/s$checked.m4a';
        await composer.extractAudioRange(widget.path, sample, start, math.min(10, length - start));
        checked++;
        final match = await acr.identify(creds, sample, at: start);
        if (match != null) found.putIfAbsent('${match.title}|${match.artists}', () => match);
      }
    } on AiException catch (e) {
      _snack(e.message);
      return;
    } on PlatformException catch (e) {
      _snack(e.message ?? "The video's sound couldn't be read.");
      return;
    } finally {
      unawaited(dir.delete(recursive: true).catchError((_) => dir));
      if (mounted) setState(() => _checkingMusic = false);
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(found.isEmpty ? 'No known music found' : 'Known music in this video'),
        content: Text(
          found.isEmpty
              ? 'ACRCloud listened to $checked pieces of the video and didn\'t recognize any song. '
                    'It can still miss music it doesn\'t know.'
              : '${found.values.map((m) => '• "${m.title}" by ${m.artists.isEmpty ? 'unknown artist' : m.artists} '
                    '(around ${formatDuration(m.at)})').join('\n')}\n\nPlatforms may mute, block or demonetize videos '
                    'with this music. Lower the video\'s sound there, or use your own music.',
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
      ),
    );
  }
  String? _writtenBy;

  /// Writes the caption, hashtags and YouTube title from what you said: on the iPhone with
  /// Apple Intelligence, or with Claude when you've added a key.
  Future<void> _writeForMe() async {
    final writer = ref.read(postWriterProvider);
    var key = ref.read(featureFlagsProvider).usesAi(AiService.claude)
        ? (await ref.read(aiKeysProvider.future))[AiService.claude]
        : null;
    if (await writer.choose(key) == PostWriterChoice.none) {
      if (!mounted) return;
      final why = await writer.whyNotOnDevice();
      if (!mounted) return;
      _snack(why);
      key = await requireAiKey(context, ref, AiService.claude, feature: 'Writing the post');
      if (key == null) return;
    }
    setState(() => _writing = true);
    try {
      var said = widget.transcript.trim();
      if (said.isEmpty) {
        // No transcript from the editor: listen to the finished video on the iPhone.
        final words = await ref.read(composerProvider).transcribe(widget.path).catchError((_) => <CaptionWordSpec>[]);
        said = words.map((w) => w.text).join(' ');
      }
      final onDevice = await writer.choose(key) == PostWriterChoice.onDevice;
      final draft = await writer.write(transcript: said, videoTitle: widget.title, claudeKey: key);
      if (!mounted) return;
      setState(() {
        _caption.text = draft.captionWithTags;
        if (draft.title.isNotEmpty) _ytTitle.text = draft.title;
        _writtenBy = onDevice ? 'Written on this iPhone with Apple Intelligence.' : 'Written by Claude.';
      });
    } on AiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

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
      final features = ref.read(featureFlagsProvider);
      setState(() {
        _facts = facts;
        // Start with every connected platform that can take this video.
        for (final p in SocialPlatform.values.where(features.posts)) {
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
      coverPath: widget.coverPath,
      coverAtMs: widget.coverAtMs,
    );
    final order = SocialPlatform.values.where(_selected.contains).toList();
    final results = await ref.read(socialHubProvider).publish(order, request, (platform, status) {
      if (mounted) setState(() => _status[platform] = status);
    });
    final usage = ref.read(usageReporterProvider);
    for (final MapEntry(key: platform, value: status) in results.entries) {
      usage.report('post', platform: platform.name, ok: status.state == PublishState.done, detail: status.error);
    }
    await _remember(results);
    await WakelockPlus.disable();
    if (mounted) {
      setState(() {
        _posting = false;
        _done = true;
      });
    }
  }

  /// Saves where the reaction was posted, then sends the numbers so the dashboard can find the posts.
  Future<void> _remember(Map<SocialPlatform, PublishStatus> results) async {
    final now = DateTime.now();
    final posted = [
      for (final MapEntry(key: platform, value: status) in results.entries)
        if (status.state == PublishState.done && status.outcome?.id != null)
          PostRecord(platform: platform.name, id: status.outcome!.id!, url: status.outcome!.url, at: now),
    ];
    final id = widget.projectId;
    if (id != null && posted.isNotEmpty) {
      try {
        final library = ref.read(libraryProvider.notifier);
        final project = (await ref.read(libraryProvider.future)).projects.where((p) => p.id == id).firstOrNull;
        if (project != null) await library.upsertProject(project.copyWith(posts: [...posted, ...project.posts]));
      } catch (e) {
        debugPrint('posts not remembered: $e');
      }
    }
    if (results.values.any((s) => s.state == PublishState.done)) unawaited(ref.read(statsSyncProvider).send());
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
    final features = ref.watch(featureFlagsProvider);
    return [
      Row(
        children: [
          const Spacer(),
          if (features.usesAi(AiService.acrCloud))
            TextButton.icon(
              onPressed: _checkingMusic ? null : _checkMusic,
              icon: _checkingMusic
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.copyright_outlined, size: 18),
              label: Text(_checkingMusic ? 'Listening…' : 'Check music'),
            ),
          TextButton.icon(
            onPressed: _writing ? null : _writeForMe,
            icon: _writing
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.auto_awesome, size: 18),
            label: Text(_writing ? 'Writing…' : 'Write it for me'),
          ),
        ],
      ),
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
      if (_writtenBy != null)
        Text('$_writtenBy Check it before posting.', style: const TextStyle(fontSize: 12, color: Colors.white54)),
      if (_selected.contains(SocialPlatform.x))
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _caption,
          builder: (context, value, _) {
            final used = XClient.length(value.text.trim());
            const most = XClient.maxLength;
            return Text(
              used <= most
                  ? 'X counts this as $used of $most.'
                  : 'X counts this as $used of $most, so X gets it cut after the last word that fits.',
              style: TextStyle(fontSize: 12, color: used <= most ? Colors.white54 : Colors.orangeAccent),
            );
          },
        ),
      for (final platform in SocialPlatform.values.where(features.posts)) _platformTile(platform, facts, accounts),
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
