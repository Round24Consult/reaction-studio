import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/publishing_queue.dart';
import 'package:reaction_studio/core/social/queue_catalog.dart';
import 'package:reaction_studio/core/social/queue_ticket.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/features/publish/queue_calendar.dart';
import 'package:reaction_studio/features/publish/queue_review.dart';

ReadyVideo _video(
  String number, {
  String description = 'Try this tool.',
  bool coverInvalid = false,
}) => ReadyVideo(
  number: number,
  sourceId: 'fake-$number',
  path: 'unused-$number.mp4',
  sha256: 'hash-$number',
  title: 'Demo $number',
  description: description,
  url: 'https://example.com/$number',
  published: false,
  coverInvalid: coverInvalid,
  links: const {},
);

PublishDestination _account(SocialPlatform platform, String name) =>
    PublishDestination(
      platform: platform,
      account: SocialAccount(
        service: platform.service,
        name: name,
        data: const {},
      ),
    );

void main() {
  final first = _account(SocialPlatform.youtube, 'First channel');
  final second = _account(SocialPlatform.youtube, 'Second channel');
  final x = _account(SocialPlatform.x, '@sample');
  final manual = _account(SocialPlatform.tiktok, 'Manual account');
  QueueReview? result;

  Future<void> open(
    WidgetTester tester, {
    bool schedule = false,
    FeatureFlags flags = const FeatureFlags(),
    bool archive = false,
    List<ReadyVideo>? videos,
    List<PublishDestination>? accounts,
    Map<String, Set<String>> blocked = const {},
    List<CalendarEntry> queued = const [],
    Future<void> Function(QueueReview)? onSchedule,
    Size size = const Size(1080, 860),
  }) async {
    result = null;
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [featureFlagsProvider.overrideWithBuild((_, _) => flags)],
        child: MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showQueueReview(
                    context,
                    videos: videos ?? [_video('006')],
                    destinations: accounts ?? [first, second, x, manual],
                    blocked: blocked,
                    archive: archive,
                    schedule: schedule,
                    queued: queued,
                    onSchedule: onSchedule,
                  );
                },
                child: const Text('Open review'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open review'));
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, String label) async {
    final finder = find.text(label);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, String action) =>
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, action))
          .onPressed !=
      null;

  Future<void> tapKey(WidgetTester tester, String key) async {
    final button = find.byKey(ValueKey(key));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Future<void> changeTime(
    WidgetTester tester,
    String number,
    String hh,
    String mm,
  ) async {
    await tapKey(tester, 'slot-time-fake-$number');
    final fields = find.descendant(
      of: find.byType(TimePickerDialog),
      matching: find.byType(EditableText),
    );
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, hh);
    await tester.enterText(fields.last, mm);
    await tester.pumpAndSettle();
    await press(tester, 'OK');
  }

  Future<DateTime> chooseNextMonth(WidgetTester tester, Finder button) async {
    final now = DateTime.now();
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    await press(tester, '12');
    await press(tester, 'OK');
    return DateTime(now.year, now.month + 1, 12);
  }

  testWidgets(
    'review respects admin restrictions on the calendar and archiving',
    (tester) async {
      await open(
        tester,
        schedule: true,
        archive: true,
        accounts: [x],
        flags: const FeatureFlags({
          'queue.calendar': false,
          'queue.archive': false,
        }),
      );
      await press(tester, x.label);
      expect(find.byKey(const ValueKey('review-calendar')), findsNothing);
      expect(find.text('Archive after posting'), findsNothing);
      expect(find.byKey(const ValueKey('slot-date-fake-006')), findsOneWidget);
      await press(tester, 'Schedule');
      expect(result!.archive, isFalse);
    },
  );

  testWidgets(
    'dates and times stick to the video when daily times change or go out of order',
    (tester) async {
      await open(
        tester,
        schedule: true,
        accounts: [x],
        videos: [_video('006'), _video('007')],
      );
      await press(tester, x.label);
      final day = await chooseNextMonth(
        tester,
        find.byIcon(Icons.event_outlined),
      );
      await chooseNextMonth(
        tester,
        find.byKey(const ValueKey('slot-date-fake-006')),
      );
      await changeTime(tester, '006', '23', '37');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Daily times'),
        '08:00, 13:00',
      );
      await tester.pumpAndSettle();
      expect(find.text('23:37'), findsOneWidget);
      expect(find.text('13:00'), findsOneWidget);
      await press(tester, 'Schedule');
      expect(result!.times, [
        DateTime(day.year, day.month + 1, 12, 23, 37),
        DateTime(day.year, day.month, 12, 13),
      ]);
    },
  );

  testWidgets('a duplicated draft minute blocks saving until reset', (
    tester,
  ) async {
    await open(
      tester,
      schedule: true,
      accounts: [x],
      videos: [_video('006'), _video('007')],
    );
    await press(tester, x.label);
    await chooseNextMonth(tester, find.byIcon(Icons.event_outlined));
    await changeTime(tester, '007', '09', '00');
    expect(find.textContaining('Same time as video 007'), findsOneWidget);
    expect(enabled(tester, 'Schedule'), isFalse);
    await tapKey(tester, 'slot-reset-fake-007');
    expect(enabled(tester, 'Schedule'), isTrue);
    expect(find.text('14:00'), findsOneWidget);
    await press(tester, 'Cancel');
    expect(result, isNull);
  });

  testWidgets('calendar editing preserves title, caption and account', (
    tester,
  ) async {
    await open(tester, schedule: true, accounts: [x]);
    await press(tester, x.label);
    final day = await chooseNextMonth(
      tester,
      find.byIcon(Icons.event_outlined),
    );
    await tester.enterText(
      find.byKey(const ValueKey('title-fake-006')),
      'Changed title',
    );
    await tester.enterText(
      find.byKey(const ValueKey('caption-fake-006')),
      'Custom text',
    );
    await tapKey(tester, 'review-calendar');
    expect(find.text('Changed title'), findsOneWidget);
    await tapKey(tester, 'calendar-edit-fake-006');
    await changeTime(tester, '006', '16', '35');
    await press(tester, 'Apply');
    expect(find.text('16:35'), findsOneWidget);
    await tapKey(tester, 'review-calendar');
    expect(find.text('16:35'), findsOneWidget);
    expect(find.text('Custom text'), findsOneWidget);
    await press(tester, 'Schedule');
    expect(
      result!.times.single,
      DateTime(day.year, day.month, day.day, 16, 35),
    );
    expect(result!.titles['fake-006'], 'Changed title');
    expect(result!.captions['fake-006'], 'Custom text');
    expect(result!.destinations, [x]);
  });

  testWidgets(
    'overlap requires confirmation of the specific reservation before saving',
    (tester) async {
      final now = DateTime.now();
      final midnight = DateTime(now.year, now.month, now.day + 1);
      final submissions = <QueueReview>[];
      await open(
        tester,
        schedule: true,
        accounts: [x],
        queued: [
          CalendarEntry(
            id: 'booked',
            number: '099',
            title: 'Booked',
            at: midnight,
            draft: false,
          ),
        ],
        onSchedule: (review) async => submissions.add(review),
      );
      await press(tester, x.label);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Daily times'),
        '00:00',
      );
      await tester.pumpAndSettle();
      expect(find.text('Already booked by video 099.'), findsOneWidget);
      await press(tester, 'Schedule');
      expect(find.text('Posting times overlap'), findsOneWidget);
      await press(tester, 'Change times');
      expect(submissions, isEmpty);
      expect(result, isNull);
      await press(tester, 'Schedule');
      await press(tester, 'Schedule anyway');
      expect(submissions.single.acknowledgedOverlaps, {'booked'});
      expect(result!.times, [midnight]);
    },
  );

  testWidgets(
    'a new conflict found while saving keeps the review open with all edits',
    (tester) async {
      final submissions = <QueueReview>[];
      await open(
        tester,
        schedule: true,
        accounts: [x],
        onSchedule: (review) async {
          submissions.add(review);
          if (submissions.length == 1) {
            throw ScheduleOverlap([
              PublicationBatch(
                id: 'new-booking',
                file: File('unused.json'),
                deliveries: [],
                ticket: QueueTicket(
                  at: review.times.single,
                  scheduled: true,
                  video: _video('008'),
                  archive: false,
                ),
              ),
            ]);
          }
        },
      );
      await press(tester, x.label);
      await tester.enterText(
        find.byKey(const ValueKey('caption-fake-006')),
        'My edits',
      );
      await tester.pumpAndSettle();
      await press(tester, 'Schedule');
      expect(result, isNull);
      expect(find.text('My edits'), findsOneWidget);
      expect(find.text('Already booked by video 008.'), findsOneWidget);
      expect(submissions.single.acknowledgedOverlaps, isEmpty);
      await press(tester, 'Schedule');
      await press(tester, 'Schedule anyway');
      expect(submissions, hasLength(2));
      expect(result!.acknowledgedOverlaps, {'new-booking'});
      expect(result!.times, submissions.first.times);
      expect(result!.captions['fake-006'], 'My edits');
    },
  );

  testWidgets(
    'skipped videos do not create false conflicts or show on the calendar',
    (tester) async {
      final now = DateTime.now();
      final midnight = DateTime(now.year, now.month, now.day + 1);
      await open(
        tester,
        schedule: true,
        accounts: [x],
        videos: [_video('006'), _video('007')],
        blocked: {
          'fake-006': {x.id},
        },
        queued: [
          CalendarEntry(
            id: 'saved',
            number: '099',
            title: 'Earlier',
            at: midnight,
            draft: false,
          ),
        ],
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Daily times'),
        '00:00',
      );
      await tester.pumpAndSettle();
      await press(tester, x.label);
      expect(find.textContaining('Already booked'), findsNothing);
      await tapKey(tester, 'review-calendar');
      final entries = tester
          .widget<QueueCalendar>(find.byType(QueueCalendar))
          .entries;
      expect(entries.map((e) => e.number), ['099', '007']);
      await press(tester, 'Schedule');
      expect(result!.acknowledgedOverlaps, isEmpty);
    },
  );

  testWidgets(
    'tailored captions remain independent and only selected destinations return edits',
    (tester) async {
      final video = ReadyVideo.fromJson({
        ..._video('006', description: 'A' * 350).toJson(),
        'platformCopy': {
          for (final p in SocialPlatform.values)
            p.name: 'Try this ${p.name} tip #Tech',
        },
      });
      await open(tester, videos: [video]);
      await press(tester, first.label);
      await press(tester, x.label);
      final xField = find.byKey(const ValueKey('caption-fake-006-x'));
      expect(find.text('Try this youtube tip #Tech'), findsOneWidget);
      expect(find.text('Try this x tip #Tech'), findsOneWidget);
      expect(find.text('Try this tiktok tip #Tech'), findsNothing);
      expect(enabled(tester, 'Publish now'), isTrue);
      await tester.enterText(xField, '🚀' * 141);
      await tester.pumpAndSettle();
      expect(enabled(tester, 'Publish now'), isFalse);
      await tester.enterText(xField, '  ');
      await tester.pumpAndSettle();
      expect(enabled(tester, 'Publish now'), isFalse);
      await tester.enterText(xField, 'A new idea #Tech');
      await tester.pumpAndSettle();
      await press(tester, x.label);
      await press(tester, x.label);
      expect(find.text('A new idea #Tech'), findsOneWidget);
      await press(tester, 'Publish now');
      expect(result!.platformCaptions['fake-006'], {
        SocialPlatform.x: 'A new idea #Tech',
        SocialPlatform.youtube: 'Try this youtube tip #Tech',
      });
    },
  );

  testWidgets(
    'review is opt-in, shows exact accounts and returns only one per platform',
    (tester) async {
      await open(tester);
      expect(enabled(tester, 'Publish now'), isFalse);
      expect(find.text(manual.label), findsNothing);
      expect(find.textContaining('TikTok is posted manually'), findsOneWidget);
      await press(tester, first.label);
      await press(tester, second.label);
      expect(
        tester.widget<CheckboxListTile>(find.byKey(ValueKey(first.id))).value,
        isFalse,
      );
      await press(tester, 'Public');
      await press(tester, 'Unlisted');
      await press(tester, 'Archive after posting');
      await press(tester, 'Publish now');
      expect(result!.destinations, [second]);
      expect(result!.times, isEmpty);
      expect(
        result!.captions['fake-006'],
        'Try this tool.\n\nhttps://example.com/006',
      );
      expect(result!.titles['fake-006'], 'Demo 006');
      expect(result!.privacy, 'unlisted');
      expect(result!.archive, isTrue);
    },
  );

  testWidgets('invalid JPEG warns without preventing video review', (
    tester,
  ) async {
    await open(tester, videos: [_video('006', coverInvalid: true)]);
    await press(tester, first.label);
    expect(find.textContaining('No cover will be sent.'), findsOneWidget);
    expect(find.byTooltip('View cover'), findsNothing);
    expect(enabled(tester, 'Publish now'), isTrue);
    await press(tester, 'Cancel');
    expect(result, isNull);
  });

  testWidgets('blocked destinations do not count or force a caption edit', (
    tester,
  ) async {
    await open(
      tester,
      videos: [
        _video('006', description: 'Y' * 300),
        _video('007', description: 'Already here https://example.com/007'),
      ],
      blocked: {
        'fake-006': {first.id, x.id},
        'fake-007': {first.id},
      },
    );
    expect(
      tester.widget<CheckboxListTile>(find.byKey(ValueKey(first.id))).onChanged,
      isNull,
    );
    await press(tester, x.label);
    expect(find.text('1 post · 1 skipped'), findsOneWidget);
    expect(find.textContaining('Skipping X'), findsOneWidget);
    expect(find.text('Shorten this caption for X.'), findsNothing);
    await press(tester, 'Publish now');
    expect(result!.destinations, [x]);
    expect(
      result!.captions['fake-007'],
      'Already here https://example.com/007',
    );
  });

  testWidgets(
    'validation uses weighted X length and the edited YouTube title',
    (tester) async {
      await open(tester);
      await press(tester, x.label);
      await press(tester, first.label);
      final caption = find.byKey(const ValueKey('caption-fake-006'));
      final title = find.byKey(const ValueKey('title-fake-006'));
      await tester.enterText(caption, '🚀' * 141);
      await tester.pumpAndSettle();
      expect(find.text('Shorten this caption for X.'), findsOneWidget);
      expect(enabled(tester, 'Publish now'), isFalse);
      final longUrl = 'https://example.com/${'q' * 300}';
      await tester.enterText(caption, 'See $longUrl');
      await tester.enterText(title, 'a' * 101);
      await tester.pumpAndSettle();
      expect(find.text('X  27 / 280'), findsOneWidget);
      expect(enabled(tester, 'Publish now'), isFalse);
      await tester.enterText(title, 'New title');
      await tester.pumpAndSettle();
      await press(tester, 'Publish now');
      expect(result!.titles, {'fake-006': 'New title'});
      expect(result!.captions, {'fake-006': 'See $longUrl'});
      expect(result!.destinations, containsAll([x, first]));
    },
  );

  testWidgets(
    'schedule advances in local time and previews the selected slots',
    (tester) async {
      final videos = [
        for (var n = 6; n <= 10; n++) _video(n.toString().padLeft(3, '0')),
      ];
      await open(
        tester,
        schedule: true,
        videos: videos,
        accounts: [x],
        archive: true,
      );
      await press(tester, x.label);
      expect(find.textContaining('Keep this Mac awake'), findsOneWidget);
      expect(find.text('09:00, 14:00, 19:00'), findsOneWidget);
      final field = find.widgetWithText(TextFormField, 'Daily times');
      for (final bad in ['24:00', '12:30, 12:30', '15:00, 14:00']) {
        await tester.enterText(field, bad);
        await tester.pumpAndSettle();
        expect(enabled(tester, 'Schedule'), isFalse);
      }
      await tester.enterText(field, '00:00, 00:01');
      await tester.pumpAndSettle();
      expect(find.text('00:00'), findsWidgets);
      final now = DateTime.now();
      await press(tester, 'Schedule');
      final times = result!.times;
      expect(times, hasLength(videos.length));
      expect(times.first.isAfter(now), isTrue);
      expect(result!.archive, isTrue);
      for (final (index, time) in times.indexed) {
        expect(time.isUtc, isFalse);
        expect(time.hour, 0);
        expect(time.minute, anyOf(0, 1));
        if (index > 0) expect(time.isAfter(times[index - 1]), isTrue);
      }
    },
  );

  testWidgets('choosing a future start date preserves the daily sequence', (
    tester,
  ) async {
    await open(
      tester,
      schedule: true,
      videos: [
        for (final n in ['006', '007', '008', '009']) _video(n),
      ],
      accounts: [x],
    );
    await press(tester, x.label);
    final now = DateTime.now();
    final day = DateTime(now.year, now.month + 1, 12);
    await tester.tap(find.byIcon(Icons.event_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    await press(tester, '12');
    await press(tester, 'OK');
    await press(tester, 'Schedule');
    expect(result!.times, [
      for (final hour in [9, 14, 19]) DateTime(day.year, day.month, 12, hour),
      DateTime(day.year, day.month, 13, 9),
    ]);
  });

  testWidgets('small windows scroll and cancelling review discards changes', (
    tester,
  ) async {
    await open(
      tester,
      schedule: true,
      accounts: [first],
      size: const Size(390, 620),
    );
    await press(tester, first.label);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('title-fake-006')),
      'Discard',
    );
    await tester.pumpAndSettle();
    await press(tester, 'Cancel');
    expect(result, isNull);
    expect(find.byType(Dialog), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
