import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/features.dart';

import '../../core/social/queue_catalog.dart';
import '../../core/social/social_models.dart';
import '../../core/social/x_client.dart';
import '../../core/social/publishing_queue.dart';
import 'queue_calendar.dart';
import 'queue_cover.dart';
import 'queue_schedule.dart';

/// The user's review only. The queue owns duplicate checks and submissions.
class QueueReview {
  const QueueReview({
    required this.destinations,
    required this.captions,
    this.platformCaptions = const {},
    required this.titles,
    required this.privacy,
    required this.times,
    this.acknowledgedOverlaps = const {},
    required this.archive,
  });

  final List<PublishDestination> destinations;
  final Map<String, String> captions, titles;
  final Map<String, Map<SocialPlatform, String>> platformCaptions;
  final String privacy;

  /// Local times in input order, or empty for immediate publishing.
  final List<DateTime> times;
  final Set<String> acknowledgedOverlaps;
  final bool archive;
}

Future<QueueReview?> showQueueReview(
  BuildContext context, {
  required List<ReadyVideo> videos,
  required List<PublishDestination> destinations,
  required Map<String, Set<String>> blocked,
  required bool schedule,
  required bool archive,
  List<CalendarEntry> queued = const [],
  Future<void> Function(QueueReview)? onSchedule,
}) => showDialog<QueueReview>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _ReviewDialog(
    videos: videos,
    destinations: {
      for (final d in destinations)
        if (d.platform != SocialPlatform.tiktok) d.id: d,
    }.values.toList(),
    blocked: blocked,
    schedule: schedule,
    archive: archive,
    queued: queued,
    onSchedule: onSchedule,
  ),
);

class _ReviewDialog extends ConsumerStatefulWidget {
  const _ReviewDialog({
    required this.videos,
    required this.destinations,
    required this.blocked,
    required this.schedule,
    required this.queued,
    required this.onSchedule,
    required this.archive,
  });

  final List<ReadyVideo> videos;
  final List<PublishDestination> destinations;
  final Map<String, Set<String>> blocked;
  final bool schedule, archive;
  final List<CalendarEntry> queued;
  final Future<void> Function(QueueReview)? onSchedule;

  @override
  ConsumerState<_ReviewDialog> createState() => _ReviewDialogState();
}

String _caption(ReadyVideo video) {
  final text = video.description.trim();
  final url = video.url.trim();
  return [
    if (text.isNotEmpty) text,
    if (url.isNotEmpty && !text.contains(url)) url,
  ].join('\n\n');
}

/// Keep local wall-clock times across month boundaries and daylight changes.
List<DateTime>? _schedule(
  DateTime start,
  DateTime now,
  String input,
  int count,
) {
  final slots = <int>[];
  for (final part in input.split(',')) {
    final match = RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)$')
        .firstMatch(part.trim());
    if (match == null) return null;
    final minutes = int.parse(match[1]!) * 60 + int.parse(match[2]!);
    if (slots.isNotEmpty && slots.last >= minutes) return null;
    slots.add(minutes);
  }
  final times = <DateTime>[];
  for (var day = 0; times.length < count; day++) {
    for (final minutes in slots) {
      final time = DateTime(
        start.year,
        start.month,
        start.day + day,
        minutes ~/ 60,
        minutes % 60,
      );
      // A nonexistent time during a clock change must not silently move a post.
      if (time.hour * 60 + time.minute != minutes || !time.isAfter(now)) {
        continue;
      }
      times.add(time);
      if (times.length == count) break;
    }
  }
  return times;
}

class _ReviewDialogState extends ConsumerState<_ReviewDialog> {
  final _selected = <SocialPlatform, PublishDestination>{};
  late final _titles = {
    for (final video in widget.videos) video.sourceId: video.title,
  };
  late final _captions = {
    for (final video in widget.videos) video.sourceId: _caption(video),
  };
  late final _byPlatform = {
    for (final video in widget.videos)
      if (video.platformCopy.isNotEmpty)
        video.sourceId: Map<SocialPlatform, String>.of(video.platformCopy),
  };
  late bool _archive = widget.archive;
  String _privacy = 'public';
  DateTime _now = DateTime.now();
  late DateTime _start = DateUtils.dateOnly(_now);
  String _slots = '09:00, 14:00, 19:00';
  bool _expired = false, _calendar = false, _saving = false;
  final _custom = <String, DateTime>{};
  late List<CalendarEntry> _queued = widget.queued;
  String? _saveError;

  void _changeSlot(String id, DateTime? at) {
    setState(() {
      if (at == null) {
        _custom.remove(id);
      } else {
        _custom[id] = at;
      }
      _saveError = null;
    });
  }

  bool _eligible(ReadyVideo video) =>
      _selected.isEmpty ||
      _selected.values.any((destination) => !_blocked(video, destination));

  ScheduleCheck _check(List<DateTime>? times) {
    return ScheduleCheck([
      ..._queued,
      if (widget.schedule && times != null)
        for (final (index, video) in widget.videos.indexed)
          if (_eligible(video))
            CalendarEntry(
              id: video.sourceId,
              number: video.number,
              title: _titles[video.sourceId]!,
              at: times[index],
              draft: true,
            ),
    ], _now);
  }

  bool _blocked(ReadyVideo video, PublishDestination d) =>
      widget.blocked[video.sourceId]?.contains(d.id) ?? false;

  bool _postsTo(ReadyVideo video, SocialPlatform platform) {
    final d = _selected[platform];
    return d != null && !_blocked(video, d);
  }

  String? _titleError(ReadyVideo video) {
    if (!_postsTo(video, SocialPlatform.youtube)) return null;
    final text = _titles[video.sourceId]!.trim();
    if (text.isEmpty) return 'Enter a YouTube title.';
    if (text.length > 100) return 'Shorten the title to 100 characters.';
    if (text.contains(RegExp(r'[<>]'))) return 'Remove < and > from the title.';
    return null;
  }

  String _text(ReadyVideo video, SocialPlatform? platform) =>
      _byPlatform[video.sourceId]?[platform] ?? _captions[video.sourceId]!;

  int? _xLength(ReadyVideo video) => _postsTo(video, SocialPlatform.x)
      ? XClient.length(_text(video, SocialPlatform.x).trim())
      : null;

  bool _missingCaption(ReadyVideo video) =>
      video.platformCopy.isNotEmpty &&
      _selected.keys.any(
        (p) => _postsTo(video, p) && _text(video, p).trim().isEmpty,
      );

  Future<void> _pickDate() async {
    final date = await pickScheduleDay(context, _start);
    if (date != null && mounted) {
      setState(() {
        _start = date;
        _now = DateTime.now();
        _expired = false;
      });
    }
  }

  Future<void> _finish(List<DateTime> times, ScheduleCheck check) async {
    if (widget.schedule && !await check.confirm(context)) return;
    if (!mounted) return;
    final now = DateTime.now();
    if (widget.schedule &&
        check.entries.any((e) => e.draft && !e.at.isAfter(now))) {
      setState(() {
        _now = now;
        if (_start.isBefore(DateUtils.dateOnly(now))) {
          _start = DateUtils.dateOnly(now);
        }
        _expired = true;
      });
      return;
    }
    final flags = ref.read(featureFlagsProvider);
    if (!flags.on(AppFeature.queueEnabled) ||
        (widget.schedule && !flags.on(AppFeature.queueSchedule))) {
      return;
    }
    final result = QueueReview(
      acknowledgedOverlaps: {
        for (final row in check.overlaps.values)
          for (final queued in row) queued.id,
      },
      destinations: _selected.values.toList(),
      captions: _captions.map((key, value) => MapEntry(key, value.trim())),
      platformCaptions: {
        for (final video in widget.videos)
          if (video.platformCopy.isNotEmpty)
            video.sourceId: {
              for (final p in _selected.keys)
                if (_postsTo(video, p)) p: _text(video, p).trim(),
            },
      },
      titles: _titles.map((key, value) => MapEntry(key, value.trim())),
      privacy: _privacy,
      times: times,
      archive: _archive && flags.on(AppFeature.queueArchive),
    );
    // Keep the form open on a conflict discovered under the posting lock.
    if (widget.schedule && widget.onSchedule != null) {
      setState(() {
        _saving = true;
        _saveError = null;
      });
      try {
        await widget.onSchedule!(result);
      } catch (error) {
        if (!mounted) return;
        setState(() {
          _saving = false;
          _now = DateTime.now();
          if (error is ScheduleOverlap) {
            final latest = {
              for (final e in [..._queued, ...queuedEntries(error.conflicts)])
                e.id: e,
            };
            _queued = latest.values.toList();
            _saveError =
                'A new slot was booked. Check the overlap before scheduling.';
          } else {
            _saveError = error.toString();
          }
        });
        return;
      }
    }
    if (mounted) Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final flags = ref.watch(featureFlagsProvider);
    final paused =
        !flags.on(AppFeature.queueEnabled) ||
        (widget.schedule && !flags.on(AppFeature.queueSchedule));
    final calendarOn = widget.schedule && flags.on(AppFeature.queueCalendar);
    final videos = widget.videos;
    final times = widget.schedule
        ? _schedule(_start, _now, _slots, videos.length)
        : <DateTime>[];
    if (widget.schedule && times != null) {
      for (final (index, video) in videos.indexed) {
        times[index] = _custom[video.sourceId] ?? times[index];
      }
    }
    final check = _check(times);
    final posts = videos.fold<int>(
      0,
      (n, v) => n + _selected.values.where((d) => !_blocked(v, d)).length,
    );
    final skipped = videos.length * _selected.length - posts;
    final invalid = videos
        .where(
          (v) =>
              _titleError(v) != null ||
              _missingCaption(v) ||
              (_xLength(v) ?? 0) > XClient.maxLength,
        )
        .firstOrNull;
    final message = switch (true) {
      _ when paused => 'Publishing paused by administrator',
      _ when videos.isEmpty => 'No videos to review',
      _ when posts == 0 => 'Choose a destination',
      _ when times == null => 'Check daily times',
      _ when check.errors.isNotEmpty =>
        'Check time for ${videos.firstWhere((v) => check.errors.containsKey(v.sourceId)).number}',
      _ when invalid != null => 'Check video ${invalid.number}',
      _ when check.overlaps.isNotEmpty =>
        '$posts ${posts == 1 ? 'post' : 'posts'} · ${check.overlaps.length} ${check.overlaps.length == 1 ? 'overlap' : 'overlaps'}',
      _ =>
        '$posts ${posts == 1 ? 'post' : 'posts'}${skipped > 0 ? ' · $skipped skipped' : ''}',
    };
    return PopScope(
      canPop: !_saving,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 960,
          height: 760,
          child: AbsorbPointer(
            absorbing: _saving,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact = constraints.maxWidth < 500;
                      return Row(
                        children: [
                          Icon(
                            widget.schedule
                                ? Icons.calendar_month_outlined
                                : Icons.send_outlined,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              widget.schedule
                                  ? 'Review schedule'
                                  : 'Review posts',
                              style: theme.textTheme.titleLarge,
                            ),
                          ),
                          if (!compact)
                            Text(
                              '${videos.length} ${videos.length == 1 ? 'video' : 'videos'}',
                              style: theme.textTheme.labelLarge,
                            ),
                          if (calendarOn) ...[
                            const SizedBox(width: 12),
                            _viewToggle(compact, times != null || _calendar),
                          ],
                        ],
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      if (calendarOn && _calendar) {
                        return QueueCalendar(
                          entries: check.entries,
                          onEdit: (entry) async {
                            final at = await editCalendarSlot(context, entry);
                            if (at != null && mounted) {
                              _changeSlot(entry.id, at);
                            }
                          },
                        );
                      }
                      final options = _options(
                        times == null,
                        flags.on(AppFeature.queueArchive),
                      );
                      Widget video(int index) => _video(
                        videos[index],
                        times == null || times.isEmpty ? null : times[index],
                        check,
                      );
                      const inset = EdgeInsets.all(16);
                      if (constraints.maxWidth < 760) {
                        return ListView.builder(
                          padding: inset,
                          itemCount: videos.length + 1,
                          itemBuilder: (_, index) =>
                              index == 0 ? options : video(index - 1),
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: 340,
                            child: SingleChildScrollView(
                              primary: false,
                              padding: inset,
                              child: options,
                            ),
                          ),
                          const VerticalDivider(width: 1),
                          Expanded(
                            child: ListView.builder(
                              primary: false,
                              padding: inset,
                              itemCount: videos.length,
                              itemBuilder: (_, index) => video(index),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                if (_saving)
                  const LinearProgressIndicator()
                else
                  const Divider(height: 1),
                if (_saveError != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Text(
                      _saveError!,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _saving ? 'Saving…' : message,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: check.errors.isNotEmpty
                                ? theme.colorScheme.error
                                : check.overlaps.isNotEmpty
                                ? const Color(0xffffca75)
                                : null,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: 6),
                      FilledButton(
                        onPressed:
                            !paused &&
                                !_saving &&
                                posts > 0 &&
                                times != null &&
                                invalid == null &&
                                check.errors.isEmpty
                            ? () => _finish(times, check)
                            : null,
                        child: Text(
                          widget.schedule ? 'Schedule' : 'Publish now',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _viewToggle(bool compact, bool enabled) {
    const key = ValueKey('review-calendar');
    final icon = _calendar
        ? Icons.view_list_outlined
        : Icons.calendar_month_outlined;
    final label = _calendar ? 'Videos' : 'Calendar';
    void toggle() => setState(() => _calendar = !_calendar);
    if (compact) {
      return IconButton.outlined(
        key: key,
        onPressed: enabled ? toggle : null,
        icon: Icon(icon),
        tooltip: label,
      );
    }
    return OutlinedButton.icon(
      key: key,
      onPressed: enabled ? toggle : null,
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
  }

  Widget _options(bool badTimes, bool archiveOn) {
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final local = MaterialLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Destinations', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          widget.destinations.isEmpty
              ? 'Connect an account in Settings. TikTok is posted manually.'
              : 'Choose one account per platform. TikTok is posted manually.',
          style: hint,
        ),
        for (final d in widget.destinations) _destination(d),
        if (ref.watch(featureFlagsProvider).on(AppFeature.postCovers) &&
            widget.videos.any(
              (v) =>
                  v.coverPath != null && _postsTo(v, SocialPlatform.instagram),
            ))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Instagram fetches each cover from a temporary public link that expires within 20 minutes.',
              style: hint,
            ),
          ),
        if (ref.watch(featureFlagsProvider).on(AppFeature.postCovers) &&
            widget.videos.any(
              (v) => v.coverPath != null && _postsTo(v, SocialPlatform.x),
            ))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Custom previews use extra X media calls and may use credits.',
              style: hint,
            ),
          ),
        if (_selected.containsKey(SocialPlatform.youtube))
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: DropdownButtonFormField<String>(
              initialValue: _privacy,
              decoration: const InputDecoration(
                labelText: 'YouTube visibility',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final value in ['public', 'unlisted', 'private'])
                  DropdownMenuItem(
                    value: value,
                    child: Text(value[0].toUpperCase() + value.substring(1)),
                  ),
              ],
              onChanged: (value) => setState(() => _privacy = value!),
            ),
          ),
        if (widget.schedule) ...[
          const Divider(height: 30),
          Text('Local schedule', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Keep this Mac awake and Reaction Studio open. Daily times skip past slots.',
            style: hint,
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.event_outlined, size: 18),
            label: Text(
              'Start ${local.formatMediumDate(_start)} ${_start.year}',
            ),
          ),
          const SizedBox(height: 14),
          TextFormField(
            initialValue: _slots,
            decoration: InputDecoration(
              labelText: 'Daily times',
              border: const OutlineInputBorder(),
              helperText: 'Use 24-hour times, separated by commas.',
              helperMaxLines: 2,
              errorText: badTimes
                  ? 'Enter times in order, like 09:00, 14:00.'
                  : null,
              errorMaxLines: 2,
            ),
            onChanged: (value) => setState(() => _slots = value),
          ),
          const SizedBox(height: 10),
          Text(
            'Change a date or time beside any video. Custom times stay fixed when you edit the daily list.',
            style: hint,
          ),
          if (_custom.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() {
                  _custom.clear();
                  _saveError = null;
                }),
                icon: const Icon(Icons.undo_rounded, size: 18),
                label: const Text('Reset all to daily times'),
              ),
            ),
          if (_expired)
            Text(
              'A time passed. Check the updated schedule and any custom times.',
              style: TextStyle(color: theme.colorScheme.error),
            ),
        ],
        if (archiveOn) ...[
          const Divider(height: 30),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Archive after posting'),
            subtitle: Text(
              'Move each video to the archive after all its selected posts succeed.',
              style: hint,
            ),
            value: _archive,
            onChanged: (value) => setState(() => _archive = value),
          ),
        ],
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _destination(PublishDestination d) {
    final count = widget.videos.where((v) => _blocked(v, d)).length;
    return CheckboxListTile(
      key: ValueKey(d.id),
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(d.label),
      subtitle: count == 0 ? null : Text('$count already posted or pending'),
      value: _selected[d.platform]?.id == d.id,
      onChanged: count == widget.videos.length
          ? null
          : (checked) => setState(() {
              if (checked == true) {
                _selected[d.platform] = d;
              } else {
                _selected.remove(d.platform);
              }
            }),
    );
  }

  Widget _captionField(
    ReadyVideo video,
    bool inactive, [
    SocialPlatform? platform,
  ]) {
    final id = video.sourceId;
    final x = platform == null || platform == SocialPlatform.x
        ? _xLength(video)
        : null;
    final text = _text(video, platform);
    return TextFormField(
      key: ValueKey(
        platform == null ? 'caption-$id' : 'caption-$id-${platform.name}',
      ),
      enabled: !inactive,
      initialValue: text,
      minLines: 3,
      maxLines: 7,
      decoration: InputDecoration(
        labelText: platform == null ? 'Caption' : '${platform.label} caption',
        alignLabelWithHint: true,
        border: const OutlineInputBorder(),
        counterText: x == null ? null : 'X  $x / ${XClient.maxLength}',
        errorText: platform != null && text.trim().isEmpty
            ? 'Enter a caption for ${platform.label}.'
            : x != null && x > XClient.maxLength
            ? 'Shorten this caption for X.'
            : null,
      ),
      onChanged: (value) => setState(() {
        if (platform == null) {
          _captions[id] = value;
        } else {
          _byPlatform[id]![platform] = value;
        }
      }),
    );
  }

  String _coverLabel(ReadyVideo video) {
    if (!ref.watch(featureFlagsProvider).on(AppFeature.postCovers)) {
      return 'Preview only · Custom covers disabled';
    }
    final targets = SocialPlatform.values
        .where((p) => p.supportsCover && _postsTo(video, p))
        .map((p) => p.label);
    if (targets.isEmpty) {
      return _selected.isEmpty
          ? 'Cover preview · Select destinations'
          : 'Cover preview only';
    }
    return 'Custom cover · ${targets.join(', ')}';
  }

  Widget _video(ReadyVideo video, DateTime? time, ScheduleCheck check) {
    final id = video.sourceId;
    final theme = Theme.of(context);
    final skip = _selected.values
        .where((d) => _blocked(video, d))
        .map((d) => d.platform.label)
        .toList();
    final inactive = skip.isNotEmpty && skip.length == _selected.length;
    final heading = Wrap(
      spacing: 12,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Video ${video.number}', style: theme.textTheme.titleSmall),
        if (time != null && !inactive)
          VideoSlotButtons(
            id: id,
            number: video.number,
            value: time,
            onChanged: (at) => _changeSlot(id, at),
            onReset: _custom.containsKey(id)
                ? () => _changeSlot(id, null)
                : null,
          ),
      ],
    );
    return Card.filled(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (video.coverPath != null)
              Row(
                children: [
                  SizedBox(
                    width: 54,
                    height: 96,
                    child: QueueCover(video: video),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        heading,
                        Text(
                          _coverLabel(video),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              )
            else
              heading,
            if (check.errors[id] ?? check.warning(id) case final String issue)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: check.errors.containsKey(id)
                          ? theme.colorScheme.error
                          : const Color(0xffffca75),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        issue,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: check.errors.containsKey(id)
                              ? theme.colorScheme.error
                              : const Color(0xffffca75),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (video.coverInvalid)
              Text(
                'Could not read video_cover.jpg. No cover will be sent.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            if (skip.isNotEmpty)
              Text(
                'Skipping ${skip.join(', ')} · already posted or pending',
                style: theme.textTheme.bodySmall,
              ),
            const SizedBox(height: 14),
            TextFormField(
              key: ValueKey('title-$id'),
              enabled: !inactive,
              initialValue: _titles[id],
              decoration: InputDecoration(
                labelText: 'Title',
                border: const OutlineInputBorder(),
                errorText: _titleError(video),
              ),
              onChanged: (value) => setState(() => _titles[id] = value),
            ),
            if (video.platformCopy.isEmpty) ...[
              const SizedBox(height: 14),
              _captionField(video, inactive),
            ] else if (_selected.isEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'Choose destinations to review their captions.',
                style: theme.textTheme.bodySmall,
              ),
            ] else
              for (final platform in _selected.keys)
                if (_postsTo(video, platform)) ...[
                  const SizedBox(height: 14),
                  _captionField(video, inactive, platform),
                ],
          ],
        ),
      ),
    );
  }
}
