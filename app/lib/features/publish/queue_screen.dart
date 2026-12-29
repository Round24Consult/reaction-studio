import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;

import '../../core/features.dart';
import '../../core/providers.dart';
import '../../core/social/publication_batch.dart';
import '../../core/social/publishing_queue.dart';
import '../../core/social/queue_catalog.dart';
import '../../core/social/queue_provider.dart';
import '../../core/social/queue_ticket.dart';
import '../../core/social/social_models.dart';
import 'queue_calendar.dart';
import 'queue_cover.dart';
import 'queue_delivery.dart';
import 'queue_review.dart';
import 'queue_schedule.dart';

enum _Tab {
  ready('Ready'),
  planned('In queue'),
  review('Needs review'),
  posted('Published');

  const _Tab(this.label);
  final String label;

  static _Tab forJob(PublicationBatch b) => switch (b.ticket!.stage) {
    QueueStage.waiting || QueueStage.running => planned,
    QueueStage.review => review,
    QueueStage.done => posted,
  };
}

class QueueScreen extends ConsumerStatefulWidget {
  const QueueScreen({super.key, this.initialId});
  final String? initialId;
  @override
  ConsumerState<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends ConsumerState<QueueScreen> {
  late final PublishingQueue queue;
  final _selected = <String>{};
  Timer? _refresh;
  _Tab _tab = _Tab.ready;
  bool _reviewing = false;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    queue = ref.read(publishingQueueProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(initial: true));
    _refresh = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted &&
          !_reviewing &&
          !queue.busy &&
          ModalRoute.of(context)?.isCurrent == true) {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({bool initial = false}) async {
    if (!mounted) return;
    if (queue.busy && initial && queue.activeId == null) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return _load(initial: true);
    }
    if (!queue.busy) {
      try {
        await queue.refresh();
      } catch (_) {
        // The queue keeps the last known records visible with a warning.
      }
    }
    if (!mounted) return;
    final target = queue.jobs
        .where((b) => b.id == widget.initialId)
        .firstOrNull;
    setState(() {
      _selected.retainAll(_ready.map((v) => v.sourceId).toSet());
      if (initial && target != null) {
        _tab = _Tab.forJob(target);
      } else if (initial && _ready.isEmpty) {
        if (queue.jobs.any((b) => b.ticket!.stage == QueueStage.review)) {
          _tab = _Tab.review;
        } else if (queue.jobs.isNotEmpty) {
          _tab = queue.jobs.any((b) => !b.ticket!.complete)
              ? _Tab.planned
              : _Tab.posted;
        }
      }
    });
  }

  List<ReadyVideo> get _ready {
    final taken = {for (final b in queue.jobs) b.ticket!.video.sourceId};
    return queue.videos
        .where((v) => !v.published && !taken.contains(v.sourceId))
        .toList();
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _open(String path, {bool reveal = false}) async {
    final r = await Process.run('/usr/bin/open', [if (reveal) '-R', path]);
    if (r.exitCode != 0) {
      _message('Could not open $path. Refresh the queue to check the file.');
    }
  }

  Future<void> _showCalendar() async {
    if (_reviewing || queue.busy) return;
    setState(() => _reviewing = true);
    try {
      await queue.refresh();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 960,
            height: 740,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 10, 10, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Publishing calendar',
                          style: Theme.of(ctx).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close calendar',
                        onPressed: () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListenableBuilder(
                    listenable: queue,
                    builder: (_, _) =>
                        QueueCalendar(entries: queuedEntries(queue.jobs)),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      _message(e.toString());
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
  }

  Future<void> _review(bool schedule) async {
    if (_reviewing || queue.busy) return;
    setState(() => _reviewing = true);
    try {
      await queue.refresh();
      final selected = _ready
          .where((v) => _selected.contains(v.sourceId))
          .toList();
      if (selected.isEmpty) return;
      final accounts = await queue.hub().store.connections();
      final destinations = [
        for (final account in accounts)
          for (final platform in SocialPlatform.values)
            if (platform != SocialPlatform.tiktok &&
                account.covers(platform) &&
                queue.enabled(platform))
              PublishDestination(account: account, platform: platform),
      ];
      if (!mounted) return;
      if (destinations.isEmpty) {
        _message('Connect an account in Settings to start publishing.');
        return;
      }
      Future<void> submit(QueueReview result) => queue.enqueue(
        videos: selected,
        destinations: result.destinations,
        titles: result.titles,
        captions: result.captions,
        platformCaptions: result.platformCaptions,
        privacy: result.privacy,
        times: result.times,
        acknowledgedOverlaps: result.acknowledgedOverlaps,
        archive: result.archive,
      );

      final result = await showQueueReview(
        context,
        videos: selected,
        destinations: destinations,
        schedule: schedule,
        blocked: queue.blockedFor(selected, destinations),
        archive: false,
        queued: schedule ? queuedEntries(queue.jobs) : const [],
        onSchedule: schedule ? submit : null,
      );
      if (result == null || !mounted) return;
      // A scheduled batch is saved inside review so conflicts keep edits intact.
      if (!schedule) await submit(result);
      if (mounted) {
        setState(() {
          _selected.clear();
          _search.clear();
          _tab = _Tab.planned;
        });
      }
      if (!schedule) {
        await queue.tick();
        if (mounted && _tab == _Tab.planned) {
          final review = queue.jobs.any(
            (b) => selected.any(
              (v) =>
                  b.ticket!.video.sourceId == v.sourceId &&
                  b.ticket!.stage == QueueStage.review,
            ),
          );
          setState(() => _tab = review ? _Tab.review : _Tab.posted);
        }
      }
    } catch (e) {
      _message(e.toString());
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
  }

  bool _matches(ReadyVideo v) => '${v.number} ${v.title} ${v.url}'
      .toLowerCase()
      .contains(_search.text.trim().toLowerCase());

  @override
  Widget build(BuildContext context) {
    final flags = ref.watch(featureFlagsProvider);
    final queueOn = flags.on(AppFeature.queueEnabled);
    final scheduleOn = queueOn && flags.on(AppFeature.queueSchedule);
    final calendarOn = queueOn && flags.on(AppFeature.queueCalendar);
    return ListenableBuilder(
      listenable: queue,
      builder: (context, _) {
        final theme = Theme.of(context);
        final busy = queue.busy || _reviewing;
        final ready = _ready;
        final jobs = queue.jobs;
        final visible = ready.where(_matches).toList();
        final shownJobs = jobs
            .where((b) => _Tab.forJob(b) == _tab && _matches(b.ticket!.video))
            .toList();
        final initial = shownJobs
            .where((b) => b.id == widget.initialId)
            .firstOrNull;
        if (initial != null) {
          shownJobs.remove(initial);
          shownJobs.insert(0, initial);
        }
        final older = queue.videos
            .where(
              (v) =>
                  v.published &&
                  !jobs.any((b) => b.ticket!.video.sourceId == v.sourceId),
            )
            .toList();
        final published = older.where(_matches).toList();
        final n = _tab == _Tab.ready
            ? visible.length
            : shownJobs.length + (_tab == _Tab.posted ? published.length : 0);
        final count = ready.where((v) => _selected.contains(v.sourceId)).length;
        final canPost = queueOn && count > 0 && !busy && queue.error == null;
        final all =
            visible.isNotEmpty &&
            visible.every((v) => _selected.contains(v.sourceId));
        return Scaffold(
          appBar: AppBar(
            title: const Text('Publishing queue'),
            actions: [
              if (MediaQuery.sizeOf(context).width >= 670) ...[
                if (calendarOn)
                  TextButton.icon(
                    onPressed: busy ? null : _showCalendar,
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: const Text('Calendar'),
                  ),
                TextButton.icon(
                  onPressed: () => _open(queue.catalog.readyPath),
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('04 Ready to Post'),
                ),
              ] else ...[
                if (calendarOn)
                  IconButton(
                    tooltip: 'Publishing calendar',
                    onPressed: busy ? null : _showCalendar,
                    icon: const Icon(Icons.calendar_month_outlined),
                  ),
                IconButton(
                  tooltip: '04 Ready to Post',
                  onPressed: () => _open(queue.catalog.readyPath),
                  icon: const Icon(Icons.folder_open_outlined),
                ),
              ],
              IconButton(
                tooltip: 'Refresh folder',
                onPressed: busy ? null : _load,
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: 'Account settings',
                onPressed: () => context.push('/settings'),
                icon: const Icon(Icons.settings_outlined),
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1280),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final tab in _Tab.values)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: ChoiceChip(
                                      showCheckmark: false,
                                      label: Text(
                                        '${tab.label}  ${tab == _Tab.ready ? ready.length : jobs.where((b) => _Tab.forJob(b) == tab).length + (tab == _Tab.posted ? older.length : 0)}',
                                      ),
                                      selected: _tab == tab,
                                      onSelected: (_) =>
                                          setState(() => _tab = tab),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 220,
                          child: TextField(
                            controller: _search,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: 'Search videos',
                              prefixIcon: const Icon(Icons.search, size: 20),
                              suffixIcon: _search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      icon: const Icon(Icons.close, size: 18),
                                      onPressed: () => setState(_search.clear),
                                    ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (!scheduleOn)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          queueOn
                              ? 'Scheduled publishing is paused by the administrator. You can still publish now.'
                              : 'Queue publishing is paused by the administrator. You can still cancel pending uploads.',
                        ),
                      ),
                    if (queue.error != null)
                      Material(
                        color: theme.colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                        child: ListTile(
                          title: Text(
                            queue.error!,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                          ),
                          leading: const Icon(Icons.warning_amber_rounded),
                          trailing: TextButton(
                            onPressed: busy ? null : _load,
                            child: const Text('Refresh'),
                          ),
                        ),
                      ),
                    if (_tab == _Tab.ready)
                      Row(
                        children: [
                          Checkbox(
                            value: all,
                            onChanged: visible.isEmpty
                                ? null
                                : (value) => setState(() {
                                    for (final v in visible) {
                                      if (value == true) {
                                        _selected.add(v.sourceId);
                                      } else {
                                        _selected.remove(v.sourceId);
                                      }
                                    }
                                  }),
                          ),
                          Text(
                            _search.text.isEmpty
                                ? 'Select all'
                                : 'Select results',
                          ),
                          const Spacer(),
                          Text(
                            'TikTok is manual',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      )
                    else if (_tab == _Tab.planned)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 12),
                        child: Text(
                          'Keep this Mac awake and Reaction Studio open. Posts over 15 minutes late wait for review.',
                        ),
                      ),
                    if (queue.busy && queue.activeId == null)
                      const LinearProgressIndicator(minHeight: 2),
                    Expanded(
                      child: !queue.loaded && busy && jobs.isEmpty
                          ? const Center(child: CircularProgressIndicator())
                          : n == 0
                          ? _empty()
                          : ListView.separated(
                              key: PageStorageKey(_tab),
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              itemCount: n,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, index) {
                                if (_tab != _Tab.ready &&
                                    index < shownJobs.length) {
                                  final b = shownJobs[index];
                                  final path = b.ticket!.videoPath;
                                  return QueueDeliveryCard(
                                    key: ValueKey(b.id),
                                    batch: b,
                                    paused:
                                        !queueOn ||
                                        (b.ticket!.scheduled && !scheduleOn),
                                    queue: queue,
                                    initiallyExpanded:
                                        widget.initialId == b.id ||
                                        _tab == _Tab.review,
                                    reveal: () => _open(path, reveal: true),
                                    preview: () => _open(path),
                                  );
                                }
                                final v = _tab == _Tab.ready
                                    ? visible[index]
                                    : published[index - shownJobs.length];
                                final selected = _selected.contains(v.sourceId);
                                void toggle() => setState(() {
                                  if (selected) {
                                    _selected.remove(v.sourceId);
                                  } else {
                                    _selected.add(v.sourceId);
                                  }
                                });
                                return Material(
                                  color: selected
                                      ? theme.colorScheme.primaryContainer
                                            .withValues(alpha: .32)
                                      : const Color(0xff1c1b20),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    side: BorderSide(
                                      color: selected
                                          ? theme.colorScheme.primary
                                          : Colors.white10,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: v.published
                                        ? () => _open(v.path)
                                        : toggle,
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        2,
                                        12,
                                        12,
                                        12,
                                      ),
                                      child: Row(
                                        children: [
                                          if (!v.published)
                                            Checkbox(
                                              value: selected,
                                              onChanged: (_) => toggle(),
                                            )
                                          else
                                            const Padding(
                                              padding: EdgeInsets.all(10),
                                              child: Icon(
                                                Icons.check_circle_outline,
                                              ),
                                            ),
                                          _Poster(
                                            key: ValueKey(v.sha256),
                                            video: v,
                                            play: () => _open(v.path),
                                          ),
                                          const SizedBox(width: 16),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  '${v.number}   ·   ${Uri.tryParse(v.url)?.host ?? ''}'
                                                  '${v.coverPath == null ? '' : '   ·   Custom cover'}'
                                                  '${v.platformCopy.isEmpty ? '' : '   ·   Platform captions'}',
                                                  style: theme
                                                      .textTheme
                                                      .labelMedium
                                                      ?.copyWith(
                                                        color: theme
                                                            .colorScheme
                                                            .primary,
                                                      ),
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  v.title,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .textTheme
                                                      .titleMedium,
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  v.description,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .textTheme
                                                      .bodyMedium
                                                      ?.copyWith(
                                                        color: theme
                                                            .colorScheme
                                                            .onSurfaceVariant,
                                                      ),
                                                ),
                                                if (v.coverInvalid)
                                                  Text(
                                                    'Could not read video_cover.jpg. Showing a video frame.',
                                                    style: theme
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                          color: theme
                                                              .colorScheme
                                                              .error,
                                                        ),
                                                  ),
                                                if (v.links.isNotEmpty)
                                                  Text(
                                                    'Published on ${v.links.keys.map((p) => p.label).join(', ')}',
                                                    style: theme
                                                        .textTheme
                                                        .labelMedium,
                                                  ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          if (v.platformCopy[SocialPlatform
                                                  .tiktok]
                                              case final text?)
                                            CopyTikTokCaption(text),
                                          IconButton(
                                            tooltip: 'Show in Finder',
                                            onPressed: () =>
                                                _open(v.path, reveal: true),
                                            icon: const Icon(
                                              Icons.folder_open_outlined,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                    if (_tab == _Tab.ready) ...[
                      const Divider(height: 18),
                      Row(
                        children: [
                          Text(
                            '$count selected',
                            style: theme.textTheme.titleSmall,
                          ),
                          if (count > 0)
                            TextButton(
                              onPressed: () => setState(_selected.clear),
                              child: const Text('Clear'),
                            ),
                          const Spacer(),
                          if (scheduleOn)
                            OutlinedButton.icon(
                              onPressed: canPost ? () => _review(true) : null,
                              icon: const Icon(Icons.event_outlined),
                              label: const Text('Schedule…'),
                            ),
                          const SizedBox(width: 10),
                          FilledButton.icon(
                            onPressed: canPost ? () => _review(false) : null,
                            icon: const Icon(Icons.send_outlined),
                            label: const Text('Review & publish'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _empty() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.video_library_outlined,
          size: 38,
          color: Colors.white54,
        ),
        const SizedBox(height: 12),
        Text(
          _search.text.isNotEmpty
              ? 'No videos match this search.'
              : switch (_tab) {
                  _Tab.ready =>
                    queue.error != null ? 'The folder could not be loaded.' : 'New final videos in 04 Ready to Post will appear here.',
                  _Tab.planned => 'No videos are waiting to publish.',
                  _Tab.review => 'No uploads need your attention.',
                  _Tab.posted => 'Confirmed posts will appear here.',
                },
        ),
      ],
    ),
  );
}

class _Poster extends ConsumerStatefulWidget {
  const _Poster({super.key, required this.video, required this.play});
  final ReadyVideo video;
  final VoidCallback play;
  @override
  ConsumerState<_Poster> createState() => _PosterState();
}

class _PosterState extends ConsumerState<_Poster> {
  late final Future<String> _image = _thumbnail();

  Future<String> _thumbnail() async {
    final dir = p.join(queueTemp, widget.video.sha256);
    final composer = ref.read(composerProvider);
    await Directory(dir).create(recursive: true);
    final shots = await composer.thumbnails(
      widget.video.path,
      [.42],
      dir,
      maxSide: 244,
    );
    return shots.firstOrNull ?? '';
  }

  String get queueTemp =>
      p.join(Directory.systemTemp.path, 'rs-publishing-posters');

  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Preview video',
    child: InkWell(
      onTap: widget.play,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: SizedBox(
          width: 56,
          height: 98,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Colors.black26),
              QueueCover(
                video: widget.video,
                expandable: false,
                frame: (_) => FutureBuilder<String>(
                  future: _image,
                  builder: (context, snapshot) =>
                      snapshot.hasData && snapshot.data!.isNotEmpty
                      ? Image.file(
                          File(snapshot.data!),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              Align(
                alignment: widget.video.coverPath == null
                    ? Alignment.center
                    : const Alignment(.9, .93),
                child: Icon(
                  Icons.play_circle_fill,
                  size: widget.video.coverPath == null ? 26 : 19,
                  color: Colors.white,
                  shadows: const [Shadow(blurRadius: 6)],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
