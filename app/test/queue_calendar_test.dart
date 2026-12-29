import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/features/publish/queue_calendar.dart';

CalendarEntry _entry(String number, DateTime at, {bool draft = true}) =>
    CalendarEntry(
      id: 'item-$number',
      number: number,
      at: at,
      title: 'Title $number',
      draft: draft,
    );

Future<void> _open(
  WidgetTester tester,
  List<CalendarEntry> entries, {
  DateTime? initialDay,
  ValueChanged<CalendarEntry>? onEdit,
  Size size = const Size(920, 580),
  double textScale = 1,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: QueueCalendar(
            entries: entries,
            initialDay: initialDay,
            onEdit: onEdit,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'selected day shows queued and draft entries in chronological order with same-minute warning',
    (tester) async {
      final morning = _entry('004', DateTime(2027, 1, 2, 9), draft: false);
      final first = _entry(
        '005',
        DateTime(2027, 1, 2, 13, 35, 42).toUtc(),
        draft: false,
      );
      final second = _entry('007', DateTime(2027, 1, 2, 13, 35));
      final entries = [
        second,
        first,
        morning,
        _entry('006', DateTime(2027, 1, 1, 20), draft: false),
      ];
      CalendarEntry? edited;
      await _open(tester, entries, onEdit: (e) => edited = e);
      expect(find.text('Title 006'), findsNothing);
      expect(find.text('09:00'), findsOneWidget);
      expect(find.text('13:35'), findsNWidgets(2));
      expect(find.text('Same time'), findsNWidgets(3));
      expect(
        tester.getTopLeft(find.text('Title 004')).dy,
        lessThan(tester.getTopLeft(find.text('Title 007')).dy),
      );
      expect(find.text('Edit'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('calendar-edit-item-007')));
      await tester.pumpAndSettle();
      expect(edited, second);
      expect(entries.first, second);
      await tester.tap(find.byKey(const ValueKey('calendar-day-2027-1-1')));
      await tester.pumpAndSettle();
      expect(find.text('Title 006'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Title 004'), findsNothing);
    },
  );

  testWidgets('an edited draft follows its new date even across years', (
    tester,
  ) async {
    final initial = DateTime(2026, 12, 31, 18, 30);
    await _open(tester, [_entry('011', initial), _entry('012', initial)]);
    expect(find.text('December 2026'), findsOneWidget);
    expect(find.text('Same time'), findsNWidgets(3));
    await _open(tester, [
      _entry('011', initial),
      _entry('012', DateTime(2027, 1, 22, 16)),
    ]);
    expect(find.text('January 2027'), findsOneWidget);
    expect(find.text('16:00'), findsOneWidget);
    expect(find.text('Same time'), findsNothing);
    expect(find.text('Title 011'), findsNothing);
    await tester.tap(find.byTooltip('Previous month'));
    await tester.pumpAndSettle();
    expect(find.text('Title 011'), findsOneWidget);
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    expect(find.text('16:00'), findsOneWidget);
  });

  testWidgets(
    'read-only calendar honours initial day, leap years, empty days and Today',
    (tester) async {
      await _open(tester, [
        _entry('011', DateTime(2028, 2, 29, 7, 15)),
      ], initialDay: DateTime(2028, 2, 1));
      expect(find.text('No videos on this day'), findsOneWidget);
      expect(find.text('30'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('calendar-day-2028-2-29')));
      await tester.pumpAndSettle();
      expect(find.text('07:15'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
      await tester.tap(find.text('Today'));
      await tester.pumpAndSettle();
      final local = MaterialLocalizations.of(
        tester.element(find.byType(QueueCalendar)),
      );
      expect(find.text(local.formatFullDate(DateTime.now())), findsOneWidget);
      await _open(tester, []);
      expect(find.text('No scheduled videos yet'), findsOneWidget);
    },
  );

  testWidgets('narrow dialog scrolls to the agenda for the selected date', (
    tester,
  ) async {
    final changed = DateTime(2027, 5, 2, 16);
    await _open(
      tester,
      [for (int i = 0; i < 8; i++) _entry('00$i', changed)],
      size: const Size(318, 340),
      textScale: 1.3,
      onEdit: (e) {},
      initialDay: DateTime(2027, 5, 11),
    );
    await tester.tap(find.byKey(const ValueKey('calendar-day-2027-5-2')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Title 000').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('Title 007'));
    await tester.pumpAndSettle();
    expect(find.text('Title 007').hitTestable(), findsOneWidget);
  });
}
