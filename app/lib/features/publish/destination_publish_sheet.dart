import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/features.dart';
import '../../core/models/reaction_project.dart';
import '../../core/providers.dart';
import '../../core/social/publication_batch.dart';
import '../../core/social/posting_lease.dart';
import '../../core/social/queue_provider.dart';
import '../../core/social/social_client.dart';
import '../../core/social/social_models.dart';
import '../../core/social/x_client.dart';
import '../../core/stats/stats_sync.dart';

String _deliveryStatus(Delivery d) => switch (d.state) {
  DeliveryState.unknown =>
    d.instagramReady ? 'Ready to publish' : 'Unconfirmed',
  DeliveryState.waiting => 'Waiting',
  DeliveryState.uploading => 'Uploading',
  DeliveryState.processing when d.hasCoverTarget =>
    'Video uploaded. Preparing ${d.platform.label} cover…',
  DeliveryState.processing => 'Processing',
  DeliveryState.published when d.hasCover && d.coverSent == false =>
    'Published · Cover unconfirmed',
  DeliveryState.published when d.hasCover && d.coverSent == true =>
    'Published · Cover sent',
  DeliveryState.published => 'Published',
  DeliveryState.draft => 'Draft',
  DeliveryState.failed => 'Failed',
};

class DestinationPublishSheet extends ConsumerStatefulWidget {
  const DestinationPublishSheet({
    super.key,
    required this.path,
    required this.title,
    this.coverPath,
    this.coverAtMs,
    this.resume,
    this.projectId,
  });
  final String path, title;
  final String? projectId;
  final String? coverPath;
  final int? coverAtMs;
  final PublicationBatch? resume;
  @override
  ConsumerState<DestinationPublishSheet> createState() =>
      _DestinationPublishSheetState();
}

class _DestinationPublishSheetState
    extends ConsumerState<DestinationPublishSheet> {
  final _caption = TextEditingController(), _title = TextEditingController();
  final Set<String> _selected = {};
  final Map<String, Map<String, String>> _overrides = {};
  List<PublishDestination> _destinations = [];
  VideoFacts? _facts;
  PublicationBatch? _batch;
  String? _error;
  String _privacy = 'public';
  String? _activity;
  bool get _busy => _activity != null;

  @override
  void initState() {
    super.initState();
    _title.text = widget.title;
    _batch = widget.resume;
    // Checking an existing upload does not require the original export.
    if (_batch == null) _load();
  }

  @override
  void dispose() {
    _caption.dispose();
    _title.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final info = await ref.read(composerProvider).probe(widget.path);
      final bytes = await File(widget.path).length();
      final accounts = await ref.read(socialConnectionsProvider.future);
      final flags = ref.read(featureFlagsProvider);
      if (!mounted) return;
      setState(() {
        _facts = VideoFacts(
          width: info.width,
          height: info.height,
          durationSec: info.durationSec,
          bytes: bytes,
        );
        _destinations = [
          for (final a in accounts)
            for (final p in SocialPlatform.values)
              if (a.covers(p) && flags.posts(p))
                PublishDestination(account: a, platform: p),
        ];
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _edit(PublishDestination d) async {
    final current = _overrides[d.id];
    final caption = TextEditingController(
      text: current?['caption'] ?? _caption.text,
    );
    final title = TextEditingController(text: current?['title'] ?? _title.text);
    var privacy = current?['privacy'] ?? _privacy;
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: Text(d.label),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: caption,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Caption / description',
                  ),
                ),
                if (d.platform == SocialPlatform.youtube) ...[
                  TextField(
                    controller: title,
                    maxLength: 100,
                    decoration: const InputDecoration(labelText: 'Title'),
                  ),
                  DropdownButton<String>(
                    value: privacy,
                    items: [
                      for (final p in ['public', 'unlisted', 'private'])
                        DropdownMenuItem(value: p, child: Text(p)),
                    ],
                    onChanged: (v) => set(() => privacy = v!),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == true && mounted) {
      setState(
        () => _overrides[d.id] = {
          'caption': caption.text,
          'title': title.text,
          'privacy': privacy,
        },
      );
    }
    caption.dispose();
    title.dispose();
  }

  Future<void> _applyCover(Delivery d) async {
    if (_busy || !d.canApplyCover) return;
    final confirmed = await _confirm(
      title: 'Apply saved cover?',
      message:
          'Replace the current thumbnail for “${d.request.title}” on ${d.label}? The video and its views will stay in place.',
      coverPath: d.request.coverPath,
      action: 'Apply cover',
    );
    if (mounted && confirmed) await _post(coverOnly: d);
  }

  Future<void> _post({Delivery? finishInstagram, Delivery? coverOnly}) async {
    if (_busy) return;
    setState(() {
      _activity = switch ((coverOnly, finishInstagram)) {
        (Delivery(), _) => 'Updating the ${coverOnly!.platform.label} cover…',
        (_, Delivery()) => 'Finishing your Instagram Reel…',
        _ => 'Keep Reaction Studio open until uploads finish.',
      };
      _error = null;
    });
    PostingLease? lease;
    var activated = false;
    try {
      if (Platform.isMacOS) {
        lease = await ref.read(manualPostingLeaseProvider)();
        if (coverOnly == null) {
          await lease.checkManual(widget.path, {
            for (final d in _destinations)
              if (_selected.contains(d.id)) d.platform,
            for (final d in _batch?.deliveries ?? <Delivery>[])
              if (!d.complete) d.platform,
          });
        }
        if (!mounted) return;
      }
      activated = true;
      await WakelockPlus.enable();
      if (Platform.isMacOS) {
        await const MethodChannel('reaction_studio/desktop_capture')
            .invokeMethod('publishing', {'active': true});
      }
      final flags = ref.read(featureFlagsProvider);
      final useCovers = flags.on(AppFeature.postCovers);
      if (coverOnly != null) {
        if (!useCovers || !flags.posts(coverOnly.platform)) {
          throw StateError(
            'Cover updates are disabled for ${coverOnly.platform.label}.',
          );
        }
        await _batch!.applyCover(ref.read(socialHubProvider), coverOnly);
        return;
      }
      if (_batch == null) {
        for (final d in _destinations.where((d) => _selected.contains(d.id))) {
          if (d.platform == SocialPlatform.x &&
              XClient.length(_overrides[d.id]?['caption'] ?? _caption.text) >
                  XClient.maxLength) {
            throw StateError(
              'Shorten the caption for ${d.label} using its edit button.',
            );
          }
        }
      }
      _batch ??= await PublicationBatch.create(
        ref.read(appPathsProvider).documents,
        _destinations.where((d) => _selected.contains(d.id)).toList(),
        (d) => PublishRequest(
          path: widget.path,
          facts: _facts!,
          caption: _overrides[d.id]?['caption'] ?? _caption.text,
          title: _overrides[d.id]?['title'] ?? _title.text,
          youtubePrivacy: _overrides[d.id]?['privacy'] ?? _privacy,
          coverPath: useCovers && d.platform.supportsCover
              ? widget.coverPath
              : null,
          coverAtMs: widget.coverAtMs,
        ),
        projectId: widget.projectId,
      );
      final hub = ref.read(socialHubProvider);
      if (finishInstagram != null) {
        await _batch!.finishInstagram(hub, finishInstagram);
      } else {
        if (!useCovers &&
            _batch!.deliveries.any((d) => !d.complete && d.hasCover)) {
          throw StateError(
            'Custom video covers are disabled. Enable them before retrying.',
          );
        }
        await _batch!.run(hub, () {
          if (mounted) setState(() {});
        });
      }
      if (!mounted) return;
      setState(() => _activity = 'Saving results…');
      final projectId = _batch!.projectId;
      if (projectId != null) {
        final library = await ref.read(libraryProvider.future);
        final project = library.project(projectId);
        if (project != null) {
          final posts = [...project.posts];
          for (final d in _batch!.deliveries.where(
            (d) =>
                d.state == DeliveryState.published &&
                d.remoteId != null &&
                d.remoteKind == 'published',
          )) {
            if (!posts.any(
              (p) => p.platform == d.platform.name && p.id == d.remoteId,
            )) {
              posts.add(
                PostRecord(
                  platform: d.platform.name,
                  id: d.remoteId!,
                  url: d.url,
                  at: DateTime.now(),
                ),
              );
            }
          }
          await ref
              .read(libraryProvider.notifier)
              .upsertProject(project.copyWith(posts: posts));
        }
      }
      if (mounted && _batch!.deliveries.any((d) => d.complete)) {
        // StatsSync reports its own status. A slow dashboard must not block Close.
        ref.read(statsSyncProvider).send().ignore();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      try {
        if (activated) {
          await Future.wait<void>([
            if (Platform.isMacOS)
              const MethodChannel('reaction_studio/desktop_capture')
                  .invokeMethod<void>('publishing', {'active': false}),
            WakelockPlus.disable(),
          ]);
        }
      } catch (e) {
        debugPrint('Could not release publishing locks: $e');
      } finally {
        await lease?.release();
        if (mounted) setState(() => _activity = null);
      }
    }
  }

  Future<void> _checkStatus(Delivery d) async {
    if (_busy || d.state != DeliveryState.unknown) return;
    setState(() {
      _activity = 'Checking ${d.platform.label}…';
      _error = null;
    });
    var finish = false;
    try {
      try {
        await _batch!.reconcile(ref.read(socialHubProvider), d);
      } catch (e) {
        if (mounted) {
          setState(() => _error = 'Could not check remote status: $e');
        }
        if (d.hasInstagramContainer) return;
      }
      if (!mounted || d.state != DeliveryState.unknown) return;
      if (d.hasInstagramContainer) {
        // Never queue a second upload when Instagram still has the first one.
        if (!d.instagramReady) return;
        finish = await _confirm(
          title: 'Finish publishing this Reel?',
          message:
              'Instagram has processed the video for ${d.label}. Publish that upload now? Other destinations will stay unchanged.',
          action: 'Finish publishing',
        );
      } else if (await _confirm(
        title: 'Check the destination first',
        message:
            'Open ${d.label} and confirm the video is absent before retrying. Retrying an existing post can create a duplicate.',
        action: 'I checked — enable retry',
      )) {
        d.state = DeliveryState.failed;
        await _batch!.save();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _activity = null);
    }
    if (mounted && finish) await _post(finishInstagram: d);
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
    String? coverPath,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (coverPath != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Image.file(
                  File(coverPath),
                  height: 160,
                  cacheHeight: 320,
                  errorBuilder: (_, _, _) =>
                      const Text('Cover preview unavailable'),
                ),
              ),
            Text(message),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Widget? _deliveryAction(Delivery d) {
    if (d.state == DeliveryState.unknown) {
      final action = switch (d) {
        Delivery(instagramReady: true) => 'Finish Reel',
        Delivery(hasInstagramContainer: true) => 'Check status',
        _ => 'Check / retry',
      };
      return TextButton(
        onPressed: _busy ? null : () => _checkStatus(d),
        child: Text(action),
      );
    }
    final url = d.url;
    if (url == null) return null;
    return TextButton(
      onPressed: () =>
          launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
      child: const Text('Open'),
    );
  }

  String _destinationHint(PublishDestination destination, bool useCovers) {
    final facts = _facts;
    if (facts == null) return 'Reading video…';
    final plan = planFor(destination.platform, facts);
    return plan.problem ??
        switch (destination.platform) {
          SocialPlatform.tiktok =>
            'Draft in your TikTok inbox. Finish posting in TikTok.',
          _
              when destination.platform.supportsCover &&
                  widget.coverPath != null &&
                  !useCovers =>
            'Custom covers are disabled.',
          SocialPlatform.instagram when widget.coverPath != null =>
            'Instagram fetches the cover from a temporary public link.',
          SocialPlatform.facebook when widget.coverPath != null =>
            'Cover sent after Facebook processes the video.',
          SocialPlatform.x when widget.coverPath != null =>
            'Requests a custom preview using extra X media calls.',
          SocialPlatform.youtube when widget.coverPath != null =>
            plan.kind == 'Short'
                ? 'Cover will be sent after YouTube processes the Short.'
                : 'Custom cover included.',
          SocialPlatform.youtube => 'No custom cover selected.',
          _ => 'Ready',
        };
  }

  String get _footer {
    if (_activity != null) return _activity!;
    final deliveries = _batch?.deliveries;
    if (deliveries == null) {
      return 'Publishing history is saved on this device.';
    }
    if (deliveries.any((d) => d.instagramReady)) {
      return 'Choose Finish Reel to publish your existing upload to Instagram.';
    }
    if (deliveries.any((d) => d.state == DeliveryState.unknown)) {
      return 'Check unconfirmed posts here or in Publishing history before retrying.';
    }
    if (deliveries.any((d) => !d.complete)) {
      return 'You can retry pending or failed posts here or in Publishing history.';
    }
    return 'Results saved in Publishing history.';
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        8,
        24,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Publish to your pages',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            if (_error != null)
              SelectableText(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (_batch == null) ...[
              const Text(
                'Select the exact accounts that should receive this video.',
              ),
              TextField(
                controller: _caption,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Shared caption / description',
                ),
              ),
              TextField(
                controller: _title,
                maxLength: 100,
                decoration: const InputDecoration(labelText: 'YouTube title'),
              ),
              DropdownButton<String>(
                value: _privacy,
                items: [
                  for (final p in ['public', 'unlisted', 'private'])
                    DropdownMenuItem(value: p, child: Text('YouTube: $p')),
                ],
                onChanged: _busy ? null : (v) => setState(() => _privacy = v!),
              ),
              if (_facts == null && _error == null)
                const LinearProgressIndicator(),
              if (_facts != null && _destinations.isEmpty)
                const Text(
                  'Connect accounts in Settings. You can add more than one account per platform.',
                ),
              for (final d in _destinations)
                Row(
                  children: [
                    Expanded(
                      child: CheckboxListTile(
                        value: _selected.contains(d.id),
                        title: Text(d.label),
                        subtitle: Text(
                          _destinationHint(
                            d,
                            ref
                                .watch(featureFlagsProvider)
                                .on(AppFeature.postCovers),
                          ),
                        ),
                        onChanged:
                            _busy ||
                                _facts == null ||
                                !planFor(d.platform, _facts!).ok
                            ? null
                            : (v) => setState(
                                () => v == true
                                    ? _selected.add(d.id)
                                    : _selected.remove(d.id),
                              ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Customize this destination',
                      onPressed: _busy ? null : () => _edit(d),
                      icon: const Icon(Icons.edit),
                    ),
                  ],
                ),
              FilledButton(
                onPressed: _busy || _selected.isEmpty ? null : _post,
                child: Text('Publish to ${_selected.length} destinations'),
              ),
            ] else ...[
              for (final d in _batch!.deliveries)
                ListTile(
                  title: Text(d.label),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_deliveryStatus(d)),
                      if (d.error != null) Text(d.error!),
                      if (d.note != null) Text(d.note!),
                      if (d.canApplyCover &&
                          ref
                              .watch(featureFlagsProvider)
                              .on(AppFeature.postCovers) &&
                          ref.watch(featureFlagsProvider).posts(d.platform) &&
                          (widget.resume != null || d.coverSent != true))
                        TextButton.icon(
                          onPressed: _busy ? null : () => _applyCover(d),
                          icon: const Icon(Icons.image_outlined, size: 18),
                          label: Text(
                            d.coverSent == false
                                ? 'Retry cover'
                                : 'Apply saved cover',
                          ),
                        ),
                      if (d.state == DeliveryState.uploading ||
                          d.state == DeliveryState.processing)
                        LinearProgressIndicator(
                          value: d.state == DeliveryState.processing
                              ? null
                              : d.progress,
                        ),
                    ],
                  ),
                  trailing: _deliveryAction(d),
                ),
              if (!_busy &&
                  _batch!.deliveries.any(
                    (d) =>
                        d.state == DeliveryState.failed ||
                        d.state == DeliveryState.waiting,
                  ))
                FilledButton(
                  onPressed: _post,
                  child: const Text('Retry pending / failed destinations'),
                ),
            ],
            const SizedBox(height: 12),
            Text(_footer),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  child: const Text('Close'),
                ),
                if (_batch != null && !_busy)
                  FilledButton.icon(
                    onPressed: () {
                      final router = GoRouter.of(context);
                      Navigator.pop(context);
                      router.go('/');
                    },
                    icon: const Icon(Icons.home_outlined, size: 20),
                    label: const Text('Home'),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class PublicationHistoryScreen extends ConsumerStatefulWidget {
  const PublicationHistoryScreen({super.key});
  @override
  ConsumerState<PublicationHistoryScreen> createState() =>
      _PublicationHistoryState();
}

class _PublicationHistoryState extends ConsumerState<PublicationHistoryScreen> {
  late Future<List<PublicationBatch>> _history;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _history = PublicationBatch.history(ref.read(appPathsProvider).documents);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Publishing history')),
    body: FutureBuilder<List<PublicationBatch>>(
      future: _history,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('${snapshot.error}'));
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.data!.isEmpty) {
          return const Center(
            child: Text('Your publishing batches will appear here.'),
          );
        }
        return ListView(
          children: [
            for (final batch in snapshot.data!)
              ListTile(
                title: Text(
                  batch.deliveries.firstOrNull?.request.title ?? 'Video',
                ),
                subtitle: Text(
                  batch.deliveries
                      .map((d) => '${d.label} · ${_deliveryStatus(d)}')
                      .join('\n'),
                ),
                onTap: () async {
                  if (batch.ticket != null) {
                    await context.push('/publishing-queue', extra: batch.id);
                    if (mounted) setState(_reload);
                    return;
                  }
                  final d = batch.deliveries.firstOrNull;
                  if (d == null) return;
                  await showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    builder: (_) => DestinationPublishSheet(
                      path: d.request.path,
                      title: d.request.title,
                      resume: batch,
                    ),
                  );
                  if (mounted) setState(_reload);
                },
              ),
          ],
        );
      },
    ),
  );
}
