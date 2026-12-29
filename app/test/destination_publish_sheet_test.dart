import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/posting_lease.dart';
import 'package:reaction_studio/core/social/queue_provider.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/core/stats/stats_sync.dart';
import 'package:reaction_studio/features/publish/destination_publish_sheet.dart';

class _Hub extends Fake implements SocialHub {}

class _Lease extends Fake implements PostingLease {
  @override
  Future<void> checkManual(String path, Set<SocialPlatform> targets) async {}
  @override
  Future<void> release() async {}
}

class _Stats extends Fake implements StatsSync {
  final started = Completer<void>();
  final pending = Completer<String?>();

  @override
  Future<String?> send() {
    started.complete();
    return pending.future;
  }
}

Delivery _delivery(
  SocialPlatform platform,
  DeliveryState state, {
  bool withCover = false,
}) => Delivery(
  destinationId: platform.name,
  connectionId: platform.service.name,
  platform: platform,
  label: '${platform.label} · Test',
  state: state,
  remoteId: 'saved',
  remoteKind: platform == SocialPlatform.instagram ? 'container' : 'published',
  coverSent: withCover ? false : null,
  request: PublishRequest(
    path: 'missing.mp4',
    coverPath: withCover ? 'example_cover.jpg' : null,
    facts: const VideoFacts(
      width: 1080,
      height: 1920,
      durationSec: 30,
      bytes: 32,
    ),
    caption: 'Caption',
    title: 'My Short',
  ),
);

class _Batch extends PublicationBatch {
  _Batch({bool withCover = false})
    : super(
        id: 'history',
        file: File('unused'),
        deliveries: [
          _delivery(SocialPlatform.instagram, DeliveryState.unknown),
          _delivery(
            SocialPlatform.youtube,
            DeliveryState.published,
            withCover: withCover,
          ),
          _delivery(SocialPlatform.tiktok, DeliveryState.draft),
        ],
      );
  int checks = 0, runs = 0;
  final finished = <Delivery>[];
  final covers = <Delivery>[];
  final ready = Completer<bool>();

  @override
  Future<void> applyCover(SocialHub hub, Delivery d) async {
    covers.add(d);
    d.coverSent = true;
  }

  @override
  Future<void> reconcile(SocialHub hub, Delivery d) async {
    checks++;
    d.instagramReady = await ready.future;
  }

  @override
  Future<void> finishInstagram(SocialHub hub, Delivery d) async {
    finished.add(d);
    d.state = DeliveryState.published;
    d.instagramReady = false;
  }

  @override
  Future<void> run(SocialHub hub, void Function() changed) async {
    runs++;
  }
}

void main() {
  late _Batch batch;
  late _Stats stats;
  Future<void> open(WidgetTester tester, {bool withCover = false}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('reaction_studio/desktop_capture'),
      (_) async => null,
    );
    batch = _Batch(withCover: withCover);
    stats = _Stats();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          featureFlagsProvider.overrideWithBuild(
            (_, _) => const FeatureFlags(),
          ),
          socialHubProvider.overrideWithValue(_Hub()),
          manualPostingLeaseProvider.overrideWithValue(() async => _Lease()),
          statsSyncProvider.overrideWithValue(stats),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: DestinationPublishSheet(
              path: 'missing.mp4',
              title: 'Original',
              resume: batch,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'Close returns to preview and Home leaves the results for the library',
    (tester) async {
      batch = _Batch();
      final router = GoRouter(
        initialLocation: '/player',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('Projects')),
            routes: [
              GoRoute(
                path: 'player',
                builder: (context, _) => Scaffold(
                  body: TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => DestinationPublishSheet(
                        path: 'missing.mp4',
                        title: 'Original',
                        resume: batch,
                      ),
                    ),
                    child: const Text('Show results'),
                  ),
                ),
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();
      for (final action in ['Close', 'Home']) {
        await tester.tap(find.text('Show results'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(action));
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }
      expect(find.text('Projects'), findsOneWidget);
      expect(router.canPop(), isFalse);
      expect(batch.runs, 0);
    },
  );

  testWidgets(
    'history confirms a cover retry and never republishes any video',
    (tester) async {
      await open(tester, withCover: true);
      expect(find.text('Published · Cover unconfirmed'), findsOneWidget);
      await tester.tap(find.text('Retry cover'));
      await tester.pumpAndSettle();
      expect(find.textContaining('My Short'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(batch.covers, isEmpty);
      await tester.tap(find.text('Retry cover'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply cover'));
      await tester.pumpAndSettle();
      expect(batch.covers, [batch.deliveries[1]]);
      expect(find.text('Published · Cover sent'), findsOneWidget);
      expect(batch.finished, isEmpty);
      expect(batch.runs, 0);
      expect(stats.started.isCompleted, isFalse);
    },
  );

  testWidgets(
    'check twice, cancel, then explicitly finish only the existing Reel',
    (tester) async {
      await open(tester);
      await tester.tap(find.text('Check status'));
      await tester.tap(find.text('Check status'));
      await tester.pump();
      expect(batch.checks, 1);
      expect(find.text('Checking Instagram…'), findsOneWidget);
      expect(find.text('Home'), findsNothing);
      batch.ready.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('Finish publishing this Reel?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(batch.finished, isEmpty);
      await tester.tap(find.text('Finish Reel'));
      await tester.pumpAndSettle();
      expect(batch.checks, 2);
      await tester.tap(find.text('Finish publishing'));
      await tester.pumpAndSettle();
      expect(batch.finished, [batch.deliveries.first]);
      expect(batch.runs, 0);
      expect(find.text('Published'), findsNWidgets(2));
      expect(find.text('Draft'), findsOneWidget);
      expect(stats.started.isCompleted, isTrue);
      expect(find.textContaining('Keep Reaction Studio open'), findsNothing);
      expect(find.text('Home'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Close'))
            .onPressed,
        isNotNull,
      );
      stats.pending.complete(null);
    },
  );

  for (final failCheck in [true, false]) {
    testWidgets(
      'no blind Instagram retry when check ${failCheck ? "fails" : "reports processing"}',
      (tester) async {
        await open(tester);
        await tester.tap(find.text('Check status'));
        await tester.pump();
        if (failCheck) {
          batch.ready.completeError(SocialException('Offline'));
        } else {
          batch.ready.complete(false);
        }
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Check status'), findsOneWidget);
        expect(find.textContaining('Retry pending'), findsNothing);
        expect(batch.deliveries.first.state, DeliveryState.unknown);
        expect(batch.finished, isEmpty);
        expect(batch.runs, 0);
      },
    );
  }
}
