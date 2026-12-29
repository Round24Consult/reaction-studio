import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/publishing_queue.dart';
import 'package:reaction_studio/core/social/queue_catalog.dart';
import 'package:reaction_studio/core/social/queue_provider.dart';
import 'package:reaction_studio/core/social/queue_ticket.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/features/publish/queue_screen.dart';

import 'queue_cover_fixture.dart';

const _examples = [
  'Write your first line of HTML',
  'Plan a meal with what’s in your kitchen',
  'Turn a short pitch into slides',
  'Create a logo from a sketch',
  'Remove an object from a photo',
  'Turn a list into a chart',
  'Record a walkthrough in your browser',
  'Create a vector illustration',
  'Build your CV online',
  'Add a loading animation',
];

ReadyVideo _video(int index) {
  final number = (index + 6).toString().padLeft(3, '0');
  return ReadyVideo(
    number: number,
    path: '/fake/ready/$number/video.mp4',
    sourceId: 'fixture-$number',
    sha256: 'fixture-$number',
    title: _examples[index],
    description: 'Explore this tool and follow along with the demo.',
    url: 'https://demo$number.example.com',
    published: false,
    links: const {},
  );
}

class _Covered extends ReadyVideo {
  _Covered(this.reads, {super.coverSha256 = 'initial', this.available = true})
    : super(
        number: '006',
        sourceId: 'fixture-006',
        sha256: 'fixture-006',
        path: '/fake/ready/006/video.mp4',
        title: _examples.first,
        description: 'Demo',
        url: 'https://example.org',
        published: false,
        links: const {},
      );

  final List<String> reads;
  final bool available;

  @override
  Future<Uint8List?> readCover({String? videoPath}) async {
    reads.add('$coverSha256 ${videoPath ?? path}');
    return available ? queueJpeg() : null;
  }
}

class _Store extends Fake implements SocialTokenStore {
  @override
  Future<List<SocialAccount>> connections() async => const [
    SocialAccount(
      service: SocialService.youtube,
      name: 'Studio channel',
      data: {'channelId': 'test'},
    ),
    SocialAccount(
      service: SocialService.meta,
      name: 'Studio page',
      data: {'pageId': 'fake', 'igId': 'fake'},
    ),
    SocialAccount(
      service: SocialService.x,
      name: '@studio',
      data: {'userId': 'fake'},
    ),
    SocialAccount(
      service: SocialService.tiktok,
      name: 'Manual only',
      data: {'openId': 'fake'},
    ),
  ];
}

class _Hub extends Fake implements SocialHub {
  @override
  final store = _Store();
}

class _Composer extends Fake implements ReactionComposer {
  @override
  Future<List<String>> thumbnails(
    String path,
    List<double> times,
    String outputDir, {
    int maxSide = 160,
  }) async => [];
}

// This fake only records the review result. No process, real catalog or upload.
class _Queue extends PublishingQueue {
  _Queue()
    : super(
        documents: '/fake',
        catalog: const QueueCatalog('/fake/ready'),
        hub: _Hub.new,
        enabled: (_) => true,
        probe: (_) => throw StateError('Unexpected probe'),
      ) {
    videos = List.generate(10, _video);
  }

  @override
  final List<PublicationBatch> jobs = [];
  @override
  Future<void> refresh() async {
    loaded = true;
  }

  @override
  Future<void> tick() async => fail('Unexpected attempt to post');

  final retries = <(String, String)>[];
  @override
  Future<void> retryCover(String id, String destination) async {
    retries.add((id, destination));
    jobs.single.deliveries.single.coverSent = true;
    notifyListeners();
  }

  @override
  Future<void> enqueue({
    required List<ReadyVideo> videos,
    required List<PublishDestination> destinations,
    required Map<String, String> captions,
    Map<String, Map<SocialPlatform, String>> platformCaptions = const {},
    required Map<String, String> titles,
    required String privacy,
    required List<DateTime> times,
    Set<String> acknowledgedOverlaps = const {},
    required bool archive,
  }) async {
    expect(times, hasLength(videos.length));
    for (final (index, video) in videos.indexed) {
      jobs.add(
        PublicationBatch(
          id: video.sourceId,
          file: File('/fake/${video.number}.json'),
          ticket: QueueTicket(
            video: video,
            at: times[index],
            scheduled: true,
            archive: archive,
          ),
          deliveries: [
            for (final d in destinations)
              Delivery(
                destinationId: d.id,
                connectionId: d.account.connectionId,
                platform: d.platform,
                label: d.label,
                request: PublishRequest(
                  title: titles[video.sourceId]!,
                  caption:
                      platformCaptions[video.sourceId]?[d.platform] ??
                      captions[video.sourceId]!,
                  youtubePrivacy: privacy,
                  path: video.path,
                  coverPath: d.platform.supportsCover ? video.coverPath : null,
                  facts: const VideoFacts(
                    width: 720,
                    height: 1280,
                    durationSec: 15,
                    bytes: 128,
                  ),
                ),
              ),
          ],
        ),
      );
    }
    notifyListeners();
  }
}

void main() {
  late _Queue queue;
  late bool requestedFrame;
  Future<void> open(
    WidgetTester tester, {
    ReadyVideo? onlyVideo,
    FeatureFlags flags = const FeatureFlags(),
  }) async {
    queue = _Queue();
    requestedFrame = false;
    if (onlyVideo != null) queue.videos = [onlyVideo];
    addTearDown(queue.dispose);
    await tester.binding.setSurfaceSize(const Size(900, 650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final theme = buildTheme().copyWith(platform: TargetPlatform.macOS);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          featureFlagsProvider.overrideWithBuild((_, _) => flags),
          publishingQueueProvider.overrideWithValue(queue),
          composerProvider.overrideWith((_) {
            requestedFrame = true;
            return _Composer();
          }),
        ],
        child: MaterialApp(theme: theme, home: const QueueScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ready  ${queue.videos.length}'), findsOneWidget);
    expect(find.text('0 selected'), findsOneWidget);
  }

  Future<void> press(WidgetTester tester, String label) async {
    final finder = find.text(label);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> selectAll(WidgetTester tester) async {
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
  }

  testWidgets('admin can pause schedules without disabling immediate review', (
    tester,
  ) async {
    await open(
      tester,
      flags: const FeatureFlags({
        'queue.schedule': false,
        'queue.calendar': false,
      }),
    );
    await selectAll(tester);
    expect(find.text('Schedule…'), findsNothing);
    expect(find.text('Calendar'), findsNothing);
    await press(tester, 'Review & publish');
    expect(find.text('Review posts'), findsOneWidget);
    await press(tester, 'Cancel');
    expect(queue.jobs, isEmpty);
  });

  testWidgets('a disabled queue permits no submissions from a direct route', (
    tester,
  ) async {
    await open(tester, flags: const FeatureFlags({'queue.enabled': false}));
    await selectAll(tester);
    expect(find.text('Schedule…'), findsNothing);
    expect(find.text('Calendar'), findsNothing);
    expect(find.textContaining('Queue publishing is paused'), findsOneWidget);
    await press(tester, 'Review & publish');
    expect(find.text('Review posts'), findsNothing);
    expect(queue.jobs, isEmpty);
  });

  testWidgets('copies TikTok manually, schedules only selected platform text', (
    tester,
  ) async {
    final video = ReadyVideo.fromJson({
      ..._video(0).toJson(),
      'platformCopy': {
        for (final p in SocialPlatform.values) p.name: '${p.label} tip #Tech',
      },
    });
    await open(tester, onlyVideo: video);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.byTooltip('Copy TikTok caption'));
    await tester.pumpAndSettle();
    expect(copied, 'TikTok tip #Tech');
    expect(queue.jobs, isEmpty);
    expect(find.text('0 selected'), findsOneWidget);
    await selectAll(tester);
    await press(tester, 'Schedule…');
    await press(tester, 'YouTube · Studio channel');
    await press(tester, 'Instagram · Studio page');
    await tester.enterText(
      find.byKey(const ValueKey('caption-fixture-006-youtube')),
      'Updated #Demo',
    );
    await tester.pumpAndSettle();
    await press(tester, 'Schedule');
    final batch = queue.jobs.single;
    expect(batch.deliveries.map((d) => d.request.caption), [
      'Updated #Demo',
      'Instagram tip #Tech',
    ]);
    await press(tester, video.title);
    expect(find.byTooltip('Copy TikTok caption'), findsOneWidget);
    expect(
      find.byKey(const PageStorageKey('caption-instagram')),
      findsOneWidget,
    );
    expect(find.byKey(const PageStorageKey('caption-youtube')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'poster follows cover changes on refresh and falls back to a video frame',
    (tester) async {
      final reads = <String>[];
      await open(tester, onlyVideo: _Covered(reads));
      expect(find.byType(Image), findsOneWidget);
      expect(find.byTooltip('Preview video'), findsOneWidget);
      expect(requestedFrame, isFalse);

      Future<void> refresh(ReadyVideo video) async {
        queue.videos = [video];
        await tester.tap(find.byTooltip('Refresh folder'));
        await tester.pumpAndSettle();
      }

      await refresh(_Covered(reads, coverSha256: 'replaced'));
      expect(reads, [
        'initial /fake/ready/006/video.mp4',
        'replaced /fake/ready/006/video.mp4',
      ]);
      expect(requestedFrame, isFalse);
      await refresh(_Covered(reads, coverSha256: 'missing', available: false));
      expect(requestedFrame, isTrue);
      expect(find.byType(Image), findsNothing);
      await refresh(_video(0));
      expect(find.textContaining('Custom cover'), findsNothing);
      await refresh(_Covered(reads));
      expect(find.byType(Image), findsOneWidget);
    },
  );

  testWidgets(
    'review lists selected cover destinations and Instagram link lifetime',
    (tester) async {
      await open(tester, onlyVideo: _Covered([]));
      await selectAll(tester);
      await press(tester, 'Schedule…');
      await press(tester, 'Instagram · Studio page');
      expect(find.text('Custom cover · Instagram'), findsOneWidget);
      expect(find.textContaining('temporary public link'), findsOneWidget);
      await press(tester, 'Facebook · Studio page');
      await press(tester, 'X · @studio');
      await press(tester, 'YouTube · Studio channel');
      expect(
        find.text('Custom cover · Instagram, Facebook, YouTube, X'),
        findsOneWidget,
      );
      await press(tester, 'Instagram · Studio page');
      expect(find.text('Custom cover · Facebook, YouTube, X'), findsOneWidget);
      expect(find.textContaining('temporary public link'), findsNothing);
    },
  );

  testWidgets('disabled covers remain visible as previews only', (
    tester,
  ) async {
    await open(
      tester,
      onlyVideo: _Covered([]),
      flags: const FeatureFlags({'post.covers': false}),
    );
    await selectAll(tester);
    await press(tester, 'Schedule…');
    await press(tester, 'Instagram · Studio page');
    expect(find.text('Preview only · Custom covers disabled'), findsOneWidget);
    expect(find.textContaining('temporary public link'), findsNothing);
  });

  testWidgets(
    'review shows the cover and retries only its upload after archiving',
    (tester) async {
      final reads = <String>[];
      await open(tester, onlyVideo: _Covered(reads));
      await selectAll(tester);
      await press(tester, 'Schedule…');
      expect(find.text('Cover preview · Select destinations'), findsOneWidget);
      await tester.tap(find.byTooltip('View cover'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close cover'));
      await tester.pumpAndSettle();
      await press(tester, 'YouTube · Studio channel');
      expect(find.textContaining('Custom cover · YouTube'), findsOneWidget);
      await press(tester, 'Archive after posting');
      await press(tester, 'Schedule');
      final batch = queue.jobs.single;
      expect(find.byTooltip('View cover'), findsOneWidget);
      batch.ticket!.stage = QueueStage.done;
      final d = batch.deliveries.single
        ..state = DeliveryState.published
        ..remoteKind = 'published'
        ..remoteId = 'confirmed'
        ..coverSent = false;
      queue.notifyListeners();
      await tester.pumpAndSettle();
      await press(tester, 'Published  1');
      expect(reads.last, 'initial /fake/05 Archive/Published/006/video.mp4');
      expect(find.textContaining('Check YouTube cover'), findsOneWidget);
      await press(tester, _examples.first);
      await press(tester, 'Retry cover');
      expect(queue.retries, isEmpty);
      await press(tester, 'Apply cover');
      expect(queue.retries, [(batch.id, d.destinationId)]);
      expect(find.text('Retry cover'), findsNothing);
      expect(d.state, DeliveryState.published);
    },
  );

  testWidgets('search filters selection and keeps other selected videos', (
    tester,
  ) async {
    await open(tester);
    await press(tester, _examples.first);
    expect(find.text('1 selected'), findsOneWidget);
    final field = find.byType(TextField);
    await tester.enterText(field, 'CREATE');
    await tester.pumpAndSettle();
    expect(find.text('Select results'), findsOneWidget);
    expect(find.text(_examples[3]), findsOneWidget);
    expect(find.text(_examples[7]), findsOneWidget);
    await selectAll(tester);
    expect(find.text('3 selected'), findsOneWidget);
    await tester.enterText(field, 'demo015.example.com');
    await tester.pumpAndSettle();
    expect(find.text(_examples.last), findsOneWidget);
    await tester.enterText(field, 'no such post');
    await tester.pumpAndSettle();
    expect(find.text('No videos match this search.'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    await press(tester, 'Clear');
    expect(find.text('0 selected'), findsOneWidget);
    await press(tester, 'Needs review  0');
    expect(find.text('No uploads need your attention.'), findsOneWidget);
    await press(tester, 'Published  0');
    expect(find.text('Confirmed posts will appear here.'), findsOneWidget);
    expect(queue.jobs, isEmpty);
  });

  testWidgets('review and cancel leave all ten ready videos untouched', (
    tester,
  ) async {
    await open(tester);
    await selectAll(tester);
    expect(find.text('10 selected'), findsOneWidget);
    await press(tester, 'Review & publish');
    expect(find.text('Review posts'), findsOneWidget);
    await press(tester, 'YouTube · Studio channel');
    expect(find.text('10 posts'), findsOneWidget);
    expect(find.textContaining('Manual only'), findsNothing);
    await press(tester, 'Cancel');
    expect(queue.jobs, isEmpty);
    expect(find.text('10 selected'), findsOneWidget);
    await selectAll(tester);
    expect(find.text('0 selected'), findsOneWidget);
  });

  testWidgets(
    'review schedules ten videos in order using only selected accounts',
    (tester) async {
      await open(tester);
      await selectAll(tester);
      await press(tester, 'Schedule…');
      expect(find.text('Review schedule'), findsOneWidget);
      await press(tester, 'YouTube · Studio channel');
      await press(tester, 'Instagram · Studio page');
      expect(find.text('20 posts'), findsOneWidget);
      expect(queue.jobs, isEmpty);
      await press(tester, 'Schedule');
      expect(find.text('In queue  10'), findsOneWidget);
      expect(find.text('Ready  0'), findsOneWidget);
      expect(find.textContaining('Keep this Mac awake'), findsOneWidget);
      var previous = DateTime.now();
      expect(queue.jobs, hasLength(10));
      for (final (index, batch) in queue.jobs.indexed) {
        final ticket = batch.ticket!;
        expect(ticket.at.isAfter(previous), isTrue);
        expect(ticket.stage, QueueStage.waiting);
        expect(ticket.video.number, _video(index).number);
        expect(ticket.archive, isFalse);
        expect(batch.deliveries.map((d) => d.platform), [
          SocialPlatform.youtube,
          SocialPlatform.instagram,
        ]);
        expect(
          batch.deliveries.first.request.caption,
          contains(_video(index).url),
        );
        previous = ticket.at;
      }
      await press(tester, 'Calendar');
      expect(find.text('Publishing calendar'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.text(_examples.first),
        ),
        findsOneWidget,
      );
      expect(find.text('Edit'), findsNothing);
      await tester.tap(find.byTooltip('Close calendar'));
      await tester.pumpAndSettle();
      expect(queue.jobs, hasLength(10));
      await press(tester, 'Ready  0');
      expect(find.textContaining('New final videos'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
