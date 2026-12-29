import 'package:flutter/material.dart';

import '../../core/social/publication_batch.dart';
import '../../core/social/publishing_queue.dart';
import 'queue_calendar.dart';

List<CalendarEntry> queuedEntries(Iterable<PublicationBatch> jobs) => [
  for (final b in jobs.where(occupiesSchedule))
    CalendarEntry(
      id: b.id,
      number: b.ticket!.video.number,
      title: b.deliveries.firstOrNull?.request.title ?? b.ticket!.video.title,
      at: b.ticket!.at.toLocal(),
      draft: false,
    ),
];

String _clock(BuildContext context, DateTime date) => MaterialLocalizations.of(
  context,
).formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true);

/// Compare only videos with eligible destinations. Draft IDs are source IDs,
/// queued IDs identify the exact reservation the user can acknowledge.
class ScheduleCheck {
  ScheduleCheck(this.entries, DateTime now) {
    final byMinute = <DateTime, List<CalendarEntry>>{};
    for (final entry in entries) {
      (byMinute[scheduleMinute(entry.at)] ??= []).add(entry);
    }
    for (final group in byMinute.values) {
      final drafts = group.where((e) => e.draft).toList();
      if (drafts.isEmpty) continue;
      final queued = group.where((e) => !e.draft).toList();
      for (final draft in drafts) {
        if (!draft.at.isAfter(now)) {
          errors[draft.id] = 'Choose a future time.';
        } else if (drafts.length > 1) {
          final other = drafts.firstWhere((e) => e.id != draft.id);
          errors[draft.id] =
              'Same time as video ${other.number}. Choose a different minute.';
        } else if (queued.isNotEmpty) {
          overlaps[draft] = queued;
        }
      }
    }
  }

  final List<CalendarEntry> entries;
  final errors = <String, String>{};
  final overlaps = <CalendarEntry, List<CalendarEntry>>{};

  String? warning(String id) {
    for (final row in overlaps.entries) {
      if (row.key.id == id) {
        return 'Already booked by ${row.value.map((v) => 'video ${v.number}').join(', ')}.';
      }
    }
    return null;
  }

  Future<bool> confirm(BuildContext context) async {
    if (overlaps.isEmpty) return true;
    final local = MaterialLocalizations.of(context);
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Posting times overlap'),
            content: SizedBox(
              width: 410,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'These videos share a minute with another batch. Uploads run one at a time, so some may start late.',
                    ),
                    for (final e in overlaps.entries) ...[
                      const SizedBox(height: 16),
                      Text(
                        '${local.formatMediumDate(e.key.at)} ${e.key.at.year} · ${_clock(ctx, e.key.at)}',
                        style: Theme.of(ctx).textTheme.titleSmall,
                      ),
                      Text('New · ${e.key.number}  ${e.key.title}'),
                      for (final v in e.value)
                        Text('In queue · ${v.number}  ${v.title}'),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Change times'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Schedule anyway'),
              ),
            ],
          ),
        ) ??
        false;
  }
}

Future<DateTime?> pickScheduleDay(BuildContext context, DateTime current) {
  final today = DateUtils.dateOnly(DateTime.now());
  final last = DateTime(today.year + 10, 12, 31);
  return showDatePicker(
    context: context,
    initialDate: current.isBefore(today)
        ? today
        : current.isAfter(last)
        ? last
        : current,
    firstDate: today,
    lastDate: last,
  );
}

class VideoSlotButtons extends StatelessWidget {
  const VideoSlotButtons({
    super.key,
    required this.id,
    required this.number,
    required this.value,
    required this.onChanged,
    this.onReset,
  });

  final String id, number;
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  final VoidCallback? onReset;

  Future<void> _choose(BuildContext context, bool date) async {
    var day = value;
    var clock = TimeOfDay.fromDateTime(value);
    if (date) {
      final selected = await pickScheduleDay(context, day);
      if (selected == null) return;
      day = selected;
    } else {
      final selected = await showTimePicker(
        context: context,
        initialTime: clock,
        initialEntryMode: TimePickerEntryMode.input,
        helpText: 'Time for video $number',
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
      );
      if (selected == null) return;
      clock = selected;
    }
    if (!context.mounted) return;
    final at = DateTime(day.year, day.month, day.day, clock.hour, clock.minute);
    if (!DateUtils.isSameDay(day, at) || TimeOfDay.fromDateTime(at) != clock) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Time unavailable'),
          content: const Text(
            'The local clock skips this time. Choose another minute.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    if (at != value) onChanged(at);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final local = MaterialLocalizations.of(context);
    Widget button(bool date, String label) {
      final field = date ? 'date' : 'time';
      return Tooltip(
        message: 'Change $field for video $number',
        child: OutlinedButton.icon(
          key: ValueKey('slot-$field-$id'),
          onPressed: () => _choose(context, date),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 11),
            minimumSize: const Size(0, 36),
            visualDensity: VisualDensity.compact,
            backgroundColor: onReset == null
                ? null
                : theme.colorScheme.primary.withValues(alpha: .09),
            side: BorderSide(
              color: onReset == null
                  ? theme.colorScheme.outlineVariant
                  : theme.colorScheme.primary,
            ),
          ),
          icon: Icon(
            date ? Icons.calendar_today_outlined : Icons.schedule_outlined,
            size: 16,
          ),
          label: Text(label),
        ),
      );
    }

    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      children: [
        button(true, '${local.formatMediumDate(value)} ${value.year}'),
        button(false, _clock(context, value)),
        if (onReset != null)
          IconButton(
            key: ValueKey('slot-reset-$id'),
            tooltip: 'Use daily time for video $number',
            onPressed: onReset,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.undo_rounded, size: 19),
          ),
      ],
    );
  }
}

Future<DateTime?> editCalendarSlot(BuildContext context, CalendarEntry entry) {
  var at = entry.at;
  return showDialog<DateTime>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) => AlertDialog(
        title: Text('Edit video ${entry.number}'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(entry.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 12),
            VideoSlotButtons(
              id: entry.id,
              number: entry.number,
              value: at,
              onChanged: (value) => refresh(() => at = value),
            ),
            if (!at.isAfter(DateTime.now()))
              Text(
                'Choose a future time.',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: at != entry.at && at.isAfter(DateTime.now())
                ? () => Navigator.pop(ctx, at)
                : null,
            child: const Text('Apply'),
          ),
        ],
      ),
    ),
  );
}
