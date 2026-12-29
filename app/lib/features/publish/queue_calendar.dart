import 'package:flutter/material.dart';

import '../../core/social/publishing_queue.dart' show scheduleMinute;

/// A local posting slot, whether saved in the queue or being reviewed.
@immutable
class CalendarEntry {
  const CalendarEntry({
    required this.id,
    required this.number,
    required this.title,
    required this.at,
    required this.draft,
  });

  final String id, number, title;
  final DateTime at;
  final bool draft;
}

class QueueCalendar extends StatefulWidget {
  const QueueCalendar({
    super.key,
    required this.entries,
    this.initialDay,
    this.onEdit,
  });

  final List<CalendarEntry> entries;
  final DateTime? initialDay;
  final ValueChanged<CalendarEntry>? onEdit;

  @override
  State<QueueCalendar> createState() => _QueueCalendarState();
}

const _queued = Color(0xff80deb0);
const _conflict = Color(0xffffca75);

class _QueueCalendarState extends State<QueueCalendar> {
  late DateTime _day;
  final _agendaKey = GlobalKey();
  final _days = <DateTime, List<CalendarEntry>>{};
  final _clashes = <CalendarEntry>{};

  @override
  void initState() {
    super.initState();
    _index();
    final days = _days.keys;
    final firstDraft = days.where((d) => _days[d]!.any((e) => e.draft));
    _day = DateUtils.dateOnly(
      widget.initialDay?.toLocal() ??
          firstDraft.firstOrNull ??
          days.firstOrNull ??
          DateTime.now(),
    );
  }

  @override
  void didUpdateWidget(QueueCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _index();
    // Keep the edited video in view, including when moved to another month.
    final before = {
      for (final e in oldWidget.entries)
        if (e.draft) e.id: e.at,
    };
    for (final e in widget.entries) {
      if (e.draft && before.containsKey(e.id) && before[e.id] != e.at) {
        _day = DateUtils.dateOnly(e.at.toLocal());
        break;
      }
    }
  }

  void _index() {
    _days.clear();
    _clashes.clear();
    final ordered = widget.entries.toList()
      ..sort((a, b) {
        final byTime = a.at.compareTo(b.at);
        return byTime == 0 ? a.number.compareTo(b.number) : byTime;
      });
    final occupied = <DateTime, CalendarEntry>{};
    for (final entry in ordered) {
      final at = entry.at.toLocal();
      (_days[DateUtils.dateOnly(at)] ??= []).add(entry);
      final minute = scheduleMinute(at);
      final other = occupied[minute];
      if (other != null) _clashes.addAll([other, entry]);
      occupied[minute] = entry;
    }
  }

  void _browse(int offset) {
    final start = DateUtils.addMonthsToMonthDate(_day, offset);
    setState(() {
      _day =
          _days.keys
              .where((d) => DateUtils.isSameMonth(d, start))
              .firstOrNull ??
          start;
    });
  }

  void _select(DateTime day, bool stacked) {
    setState(() => _day = day);
    if (stacked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final heading = _agendaKey.currentContext;
        if (heading != null) {
          Scrollable.ensureVisible(
            heading,
            alignment: .1,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final local = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    final entries = _days[_day] ?? const <CalendarEntry>[];
    final agenda = Column(
      key: ValueKey(_day),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          key: _agendaKey,
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
            local.formatFullDate(_day),
            style: theme.textTheme.titleMedium,
          ),
        ),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Column(
              children: [
                Icon(
                  Icons.event_available_outlined,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 10),
                Text(
                  widget.entries.isEmpty
                      ? 'No scheduled videos yet'
                      : 'No videos on this day',
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        for (final entry in entries) _video(context, entry),
      ],
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        if (bounds.maxWidth < 730) {
          return SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _month(context, true),
                const Divider(height: 28),
                agenda,
              ],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 11,
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.all(20),
                child: _month(context, false),
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              flex: 10,
              child: SingleChildScrollView(
                key: ValueKey(_day),
                primary: false,
                padding: const EdgeInsets.all(16),
                child: agenda,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _month(BuildContext context, bool stacked) {
    final local = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    final today = DateUtils.dateOnly(DateTime.now());
    final offset = DateUtils.firstDayOffset(_day.year, _day.month, local);
    final length = DateUtils.getDaysInMonth(_day.year, _day.month);
    final height = stacked ? 47.0 : 58.0;
    final month = _days.entries
        .where((e) => DateUtils.isSameMonth(e.key, _day))
        .expand((e) => e.value);
    final draftCount = month.where((e) => e.draft).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                local.formatMonthYear(_day),
                style: theme.textTheme.titleMedium,
              ),
            ),
            TextButton(
              onPressed: () => _select(today, false),
              child: const Text('Today'),
            ),
            IconButton(
              tooltip: local.previousMonthTooltip,
              onPressed: () => _browse(-1),
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              tooltip: local.nextMonthTooltip,
              onPressed: () => _browse(1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Table(
          children: [
            TableRow(
              children: [
                for (int i = 0; i < 7; i++)
                  SizedBox(
                    height: 28,
                    child: Center(
                      child: Text(
                        local.narrowWeekdays[(i + local.firstDayOfWeekIndex) %
                            7],
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            for (int start = 1 - offset; start <= length; start += 7)
              TableRow(
                children: [
                  for (int d = start; d < start + 7; d++)
                    if (d < 1 || d > length)
                      const SizedBox.shrink()
                    else
                      SizedBox(
                        height: height,
                        child: _cell(
                          context,
                          DateTime(_day.year, _day.month, d),
                          today,
                          stacked,
                        ),
                      ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 14,
          runSpacing: 8,
          children: [
            if (widget.entries.any((e) => e.draft))
              _key(context, theme.colorScheme.primary, 'Drafts · $draftCount'),
            _key(context, _queued, 'In queue · ${month.length - draftCount}'),
            if (month.any(_clashes.contains))
              _key(context, _conflict, 'Same time', warning: true),
          ],
        ),
      ],
    );
  }

  Widget _key(
    BuildContext context,
    Color color,
    String label, {
    bool warning = false,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        warning ? Icons.warning_amber_rounded : Icons.circle,
        size: warning ? 15 : 8,
        color: color,
      ),
      const SizedBox(width: 5),
      Flexible(
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: color),
        ),
      ),
    ],
  );

  Widget _cell(
    BuildContext context,
    DateTime date,
    DateTime today,
    bool stacked,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final local = MaterialLocalizations.of(context);
    final items = _days[date] ?? const <CalendarEntry>[];
    final selected = date == _day;
    final draft = items.any((e) => e.draft);
    final queued = items.any((e) => !e.draft);
    final conflict = items.any(_clashes.contains);
    final accent = conflict
        ? _conflict
        : draft
        ? scheme.primary
        : _queued;
    final radius = BorderRadius.circular(10);
    final description = [
      local.formatFullDate(date),
      if (today == date) 'Today',
      if (items.isNotEmpty)
        '${items.length} ${items.length == 1 ? 'video' : 'videos'}',
      if (conflict) 'Same time',
    ].join(', ');
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Semantics(
        label: description,
        selected: selected,
        button: true,
        excludeSemantics: true,
        onTap: () => _select(date, stacked),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: .17)
              : items.isNotEmpty
              ? accent.withValues(alpha: .075)
              : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: selected
                ? BorderSide(color: scheme.primary, width: 1.5)
                : today == date
                ? BorderSide(color: scheme.outline)
                : BorderSide.none,
          ),
          child: InkWell(
            key: ValueKey(
              'calendar-day-${date.year}-${date.month}-${date.day}',
            ),
            borderRadius: radius,
            onTap: () => _select(date, stacked),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    local.formatDecimal(date.day),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: selected || today == date
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: today == date ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                  if (items.isNotEmpty)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (conflict)
                          const Icon(
                            Icons.warning_amber_rounded,
                            color: _conflict,
                            size: 13,
                          )
                        else ...[
                          if (draft)
                            Icon(Icons.circle, size: 7, color: scheme.primary),
                          if (queued)
                            const Icon(Icons.circle, size: 7, color: _queued),
                        ],
                        const SizedBox(width: 3),
                        Text(
                          local.formatDecimal(items.length),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: accent,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _video(BuildContext context, CalendarEntry entry) {
    final theme = Theme.of(context);
    final color = entry.draft ? theme.colorScheme.primary : _queued;
    final edit = widget.onEdit;
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(entry.at.toLocal()),
      alwaysUse24HourFormat: true,
    );
    return Card.filled(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        time,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: color,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      _key(context, color, entry.draft ? 'Draft' : 'In queue'),
                      if (_clashes.contains(entry))
                        _key(context, _conflict, 'Same time', warning: true),
                    ],
                  ),
                ),
                if (entry.draft && edit != null)
                  TextButton.icon(
                    key: ValueKey('calendar-edit-${entry.id}'),
                    onPressed: () => edit(entry),
                    icon: const Icon(Icons.edit_calendar_outlined, size: 17),
                    label: const Text('Edit'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Video ${entry.number}',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (entry.title.trim().isNotEmpty)
              Text(entry.title, style: theme.textTheme.bodyLarge),
          ],
        ),
      ),
    );
  }
}
