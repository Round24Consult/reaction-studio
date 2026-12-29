import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/social/oauth.dart';
import 'package:reaction_studio/core/social/posting_lease.dart';
import 'package:reaction_studio/core/social/publication_batch.dart';
import 'package:reaction_studio/core/social/publishing_queue.dart';
import 'package:reaction_studio/core/social/queue_catalog.dart';
import 'package:reaction_studio/core/social/queue_ticket.dart';
import 'package:reaction_studio/core/social/social_client.dart';
import 'package:reaction_studio/core/social/social_hub.dart';
import 'package:reaction_studio/core/social/social_models.dart';

import 'queue_cover_fixture.dart';

const youtube = SocialPlatform.youtube;
const facebook = SocialPlatform.facebook;
const tiktok = SocialPlatform.tiktok;

const _channel = SocialAccount(
  service: SocialService.youtube,
  name: 'Test channel',
  data: {'channelId': 'channel', 'accessToken': 'test-only-token'},
);
const _page = SocialAccount(
  service: SocialService.meta,
  name: 'Test page',
  data: {'pageId': 'page', 'igId': 'profile'},
);
const _inbox = SocialAccount(
  service: SocialService.tiktok,
  name: 'Test inbox',
  data: {'openId': 'inbox'},
);
const _target = {
  youtube: PublishDestination(account: _channel, platform: youtube),
  facebook: PublishDestination(account: _page, platform: facebook),
  tiktok: PublishDestination(account: _inbox, platform: tiktok),
};
const _links = {
  youtube: 'https://youtube.com/shorts/testclip001',
  facebook: 'https://www.facebook.com/reel/12345678',
};

// No platform channel, live token store, HTTP client or provider SDK in this fixture.
class _Store extends Fake implements SocialTokenStore {
  final accounts = [_channel, _page, _inbox];
  @override
  Future<List<SocialAccount>> connections() async => [...accounts];
}

class _Client extends Fake implements SocialClient {
  final sent = <SocialPlatform>[];
  final requests = <PublishRequest>[];
  SocialPlatform? lostResponse;

  @override
  Future<PublishOutcome> publish(
    SocialPlatform platform,
    SocialAccount account,
    PublishRequest request,
    void Function(double) progress,
  ) async {
    sent.add(platform);
    requests.add(request);
    if (platform == lostResponse) throw const SocketException('Response lost');
    final id = platform == youtube ? 'testclip001' : '12345678';
    await request.checkpoint?.call('published', id);
    return PublishOutcome(id: id, url: _links[platform]);
  }
}

class _Hub extends Fake implements SocialHub {
  @override
  final _Store store = _Store();
  SocialAccount? expired;
  final client = _Client();
  @override
  Map<SocialService, SocialClient> get clients => {
    for (final service in SocialService.values) service: client,
  };
  @override
  Future<SocialAccount> fresh(SocialAccount account) async {
    if (account == expired) throw SocialException('Reconnect first.');
    return account;
  }
}

class _Catalog extends QueueCatalog {
  _Catalog(super.readyPath);
  final packages = <ReadyVideo>[];
  final writes =
      <
        ({
          String number,
          Map<SocialPlatform, String> links,
          bool complete,
          bool archive,
        })
      >[];
  bool failWrite = false;

  Future<ReadyVideo> add(
    String number, {
    Map<SocialPlatform, String> links = const {},
  }) async {
    final path = '$readyPath/$number - Test/video.mp4';
    final bytes = utf8.encode(number);
    await File(path).create(recursive: true);
    await File(path).writeAsBytes(bytes);
    final video = ReadyVideo(
      number: number,
      sourceId: sha256.convert(utf8.encode('source-$number')).toString(),
      sha256: sha256.convert(bytes).toString(),
      path: path,
      title: 'Title $number',
      description: 'Description $number',
      url: 'https://example.org/$number',
      published: false,
      links: links,
    );
    packages.add(video);
    return video;
  }

  @override
  Future<List<ReadyVideo>> scan() async => [...packages];

  @override
  Future<ReadyVideo> verify(ReadyVideo video) async {
    final current = packages.singleWhere((v) => v.sourceId == video.sourceId);
    final file = File(video.path);
    if (!await file.exists() ||
        sha256.convert(await file.readAsBytes()).toString() != video.sha256) {
      throw SocialException('The ready package is missing or changed.');
    }
    return current;
  }

  @override
  Future<void> record(
    ReadyVideo video,
    Map<SocialPlatform, String> links, {
    required bool complete,
    required bool archive,
  }) async {
    if (failWrite) throw SocialException('Catalog unavailable.');
    writes.add((
      number: video.number,
      links: Map.of(links),
      complete: complete,
      archive: archive,
    ));
  }
}

void main() {
  late Directory temp;
  late _Catalog catalog;
  late _Hub hub;
  late ReadyVideo first;
  late DateTime now;
  late PublishingQueue queue;
  late List<bool> locks;
  late Set<SocialPlatform> disabled;
  late bool queueOn, scheduleOn, archiveOn, coversOn;
  late int refreshes;
  void Function()? onRefresh;

  Future<void> restart() async {
    final controller = PublishingQueue(
      documents: temp.path,
      catalog: catalog,
      hub: () => hub,
      enabled: (platform) => !disabled.contains(platform),
      queueEnabled: () => queueOn,
      scheduleEnabled: () => scheduleOn,
      archiveEnabled: () => archiveOn,
      coversEnabled: () => coversOn,
      refreshFlags: () async {
        refreshes++;
        onRefresh?.call();
      },
      clock: () => now,
      awake: (active) async => locks.add(active),
      probe: (path) async => VideoFacts(
        width: 720,
        height: 1280,
        durationSec: 15,
        bytes: await File(path).length(),
      ),
    );
    addTearDown(controller.dispose);
    await controller.refresh();
    queue = controller;
  }

  Future<void> enqueue({
    List<ReadyVideo>? videos,
    List<SocialPlatform> targets = const [youtube],
    List<DateTime> times = const [],
    Set<String> acknowledgedOverlaps = const {},
    bool archive = true,
  }) {
    final selected = videos ?? [first];
    return queue.enqueue(
      videos: selected,
      destinations: [for (final p in targets) _target[p]!],
      captions: {
        for (final v in selected) v.sourceId: 'Edited caption ${v.number}',
      },
      titles: {
        for (final v in selected) v.sourceId: 'Edited title ${v.number}',
      },
      privacy: 'unlisted',
      times: times,
      acknowledgedOverlaps: acknowledgedOverlaps,
      archive: archive,
    );
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('publishing-queue-');
    addTearDown(() => temp.delete(recursive: true));
    catalog = _Catalog('${temp.path}/04 Ready to Post');
    first = await catalog.add('006');
    hub = _Hub();
    now = DateTime(2027, 2, 1, 9);
    locks = [];
    disabled = {};
    queueOn = scheduleOn = archiveOn = coversOn = true;
    refreshes = 0;
    onRefresh = null;
    await restart();
  });

  test(
    'disabled queue, schedule and archive reject new requests independently',
    () async {
      final due = now.add(const Duration(hours: 1));
      queueOn = false;
      await expectLater(enqueue(archive: false), throwsStateError);
      queueOn = true;
      scheduleOn = false;
      await expectLater(enqueue(times: [due]), throwsStateError);
      archiveOn = false;
      await expectLater(enqueue(), throwsStateError);
      expect(await PublicationBatch.history(temp.path), isEmpty);
      await enqueue(archive: false);
      await queue.tick();
      expect(hub.client.sent, [youtube]);
      expect(catalog.writes.single.archive, isFalse);
    },
  );

  test('a disabled queue pauses even immediate jobs found at launch and allows cancellation', () async {
    await enqueue();
    await restart();
    onRefresh = () => queueOn = false;
    await queue.tick();
    expect(refreshes, 1);
    final paused = queue.jobs.single;
    expect(paused.ticket!.stage, QueueStage.waiting);
    expect(locks, isEmpty);
    await queue.cancel(paused.id);
    expect(queue.jobs, isEmpty);
    expect(hub.client.sent, isEmpty);
  });

  test(
    'refresh only when due, preserve paused bookings and allow immediate posts',
    () async {
      final at = now.add(const Duration(hours: 1));
      await enqueue(times: [at]);
      await restart();
      await queue.tick();
      expect(refreshes, 0);
      onRefresh = () => scheduleOn = false;
      now = at;
      await queue.tick();
      now = now.add(const Duration(seconds: 15));
      await queue.tick();
      expect(refreshes, 1);
      expect(queue.jobs.singleWhere(occupiesSchedule).ticket!.at, at);
      expect(hub.client.sent, isEmpty);

      final second = await catalog.add('007');
      await enqueue(videos: [second]);
      await queue.tick();
      expect(hub.client.requests.single.path, second.path);
      expect(queue.jobs.singleWhere(occupiesSchedule).ticket!.at, at);

      now = at.add(const Duration(minutes: 16));
      onRefresh = () => scheduleOn = true;
      await queue.tick();
      expect(hub.client.sent, [youtube]);
      final missed = queue.jobs.first;
      expect(missed.ticket!.stage, QueueStage.review);
      expect(missed.ticket!.problem, contains('Missed'));
      await queue.cancel(missed.id);
      expect(queue.jobs.single.ticket!.complete, isTrue);
    },
  );

  test('re-enabling a paused booking in time publishes once, without archiving when disabled', () async {
    final at = now.add(const Duration(hours: 1));
    await enqueue(times: [at]);
    now = at;
    queueOn = false;
    await queue.tick();
    expect(hub.client.sent, isEmpty);
    queueOn = true;
    onRefresh = () => archiveOn = false;
    await queue.tick();
    expect(catalog.writes.single.complete, isTrue);
    expect(catalog.writes.single.archive, isFalse);
    await restart();
    archiveOn = true;
    await queue.tick();
    final saved = queue.jobs.single.ticket!;
    expect(saved.complete, isTrue);
    expect(saved.archive, isFalse);
    expect(saved.videoPath, first.path);
    expect(hub.client.sent, [youtube]);
    expect(refreshes, 2);
  });

  test(
    'disabled queue blocks retry, cover upload and Reel completion',
    () async {
      await enqueue();
      hub.expired = _channel;
      await queue.tick();
      final b = queue.jobs.single;
      expect(b.ticket!.stage, QueueStage.review);
      hub.expired = null;
      queueOn = false;
      final paused = throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'reason',
          contains('paused'),
        ),
      );
      await expectLater(queue.retry(b.id), paused);
      await expectLater(queue.retryCover(b.id, _target[youtube]!.id), paused);
      await expectLater(
        queue.check(b.id, _target[youtube]!.id, finish: true),
        paused,
      );
      expect(hub.client.sent, isEmpty);
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
      await queue.cancel(b.id);
      expect(queue.jobs, isEmpty);
    },
  );

  test(
    'scheduled YouTube and Facebook deliveries share the reviewed JPEG',
    () async {
      final jpeg = queueJpeg();
      final covered = ReadyVideo.fromJson({
        ...first.toJson(),
        'coverSha256': sha256.convert(jpeg).toString(),
      });
      catalog.packages[0] = covered;
      await File(covered.coverPath!).writeAsBytes(jpeg);
      final at = now.add(const Duration(minutes: 20));
      await enqueue(
        videos: [covered],
        targets: [youtube, facebook],
        times: [at],
      );
      await restart();
      final batch = queue.jobs.single;
      expect(batch.ticket!.video.coverSha256, covered.coverSha256);
      expect(
        await batch.file.readAsString(),
        isNot(contains(base64Encode(jpeg))),
      );
      now = at;
      await queue.tick();
      expect(hub.client.sent, unorderedEquals([youtube, facebook]));
      final youtubeRequest =
          hub.client.requests[hub.client.sent.indexOf(youtube)];
      expect(youtubeRequest.coverPath, covered.coverPath);
      expect(youtubeRequest.coverBytes, jpeg);
      final other = hub.client.requests[hub.client.sent.indexOf(facebook)];
      expect(other.coverPath, covered.coverPath);
      expect(other.coverBytes, jpeg);
      expect(
        queue.jobs.single.deliveries.every((d) => d.coverSent == true),
        isTrue,
      );
    },
  );

  Future<ReadyVideo> withImage() async {
    final jpeg = queueJpeg();
    final video = ReadyVideo.fromJson({
      ...first.toJson(),
      'coverSha256': sha256.convert(jpeg).toString(),
    });
    catalog.packages[0] = video;
    await File(video.coverPath!).writeAsBytes(jpeg);
    return video;
  }

  test(
    'Facebook alone requires the exact reviewed bytes at enqueue and send',
    () async {
      final video = await withImage();
      await expectLater(enqueue(targets: [facebook]), throwsStateError);
      await enqueue(videos: [video], targets: [facebook]);
      catalog.packages[0] = first;
      await queue.tick();
      expect(hub.client.sent, isEmpty);
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
      expect(queue.jobs.single.ticket!.problem, contains('reviewed cover'));
    },
  );

  test(
    'switching off covers preserves a review made without an attachment',
    () async {
      final video = await withImage();
      coversOn = false;
      await enqueue(videos: [video], targets: [facebook, youtube]);
      coversOn = true;
      await restart();
      await queue.tick();
      expect(hub.client.sent, hasLength(2));
      for (final r in hub.client.requests) {
        expect(r.coverPath, isNull);
        expect(r.coverBytes, isNull);
      }
    },
  );

  test(
    'a new restriction pauses scheduled custom covers before any upload',
    () async {
      final video = await withImage();
      final at = now.add(const Duration(minutes: 20));
      await enqueue(videos: [video], targets: [facebook], times: [at]);
      now = at;
      onRefresh = () => coversOn = false;
      await queue.tick();
      expect(hub.client.sent, isEmpty);
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
      expect(
        queue.jobs.single.ticket!.problem,
        contains('covers are disabled'),
      );
    },
  );

  test(
    'a scheduled video sends each reviewed caption once after restart',
    () async {
      final item = ReadyVideo.fromJson({
        ...first.toJson(),
        'platformCopy': {
          for (final p in SocialPlatform.values)
            p.name: '${p.label} copy #Demo',
        },
      });
      catalog.packages[0] = item;
      final at = now.add(const Duration(minutes: 20));
      await queue.enqueue(
        videos: [item],
        destinations: [_target[youtube]!, _target[facebook]!],
        captions: {item.sourceId: 'Shared fallback'},
        platformCaptions: {
          item.sourceId: {youtube: 'Reviewed YouTube #Demo'},
        },
        titles: {item.sourceId: item.title},
        privacy: 'unlisted',
        times: [at],
        archive: false,
      );
      expect(hub.client.sent, isEmpty);
      await restart();
      expect(
        queue.jobs.single.ticket!.video.platformCopy[tiktok],
        'TikTok copy #Demo',
      );
      now = at;
      await queue.tick();
      expect(hub.client.sent, unorderedEquals([youtube, facebook]));
      expect(
        hub.client.requests[hub.client.sent.indexOf(youtube)].caption,
        'Reviewed YouTube #Demo',
      );
      expect(
        hub.client.requests[hub.client.sent.indexOf(facebook)].caption,
        'Facebook copy #Demo',
      );
    },
  );

  test('persist edited copy before sending, save links and never replay on restart', () async {
    expect(queue.videos.single.number, first.number);
    await enqueue(targets: [youtube, facebook]);
    expect(hub.client.sent, isEmpty);
    final file = queue.jobs.single.file;
    final saved = await PublicationBatch.load(file);
    expect(saved.ticket!.stage, QueueStage.waiting);
    expect(saved.ticket!.scheduled, isFalse);
    expect(await file.readAsString(), isNot(contains('test-only-token')));
    await queue.tick();
    expect(hub.client.sent, unorderedEquals([youtube, facebook]));
    expect(hub.client.requests.first.caption, 'Edited caption 006');
    final request = saved.deliveries
        .firstWhere((d) => d.platform == youtube)
        .request;
    expect(request.title, 'Edited title 006');
    expect(request.youtubePrivacy, 'unlisted');
    expect(request.coverPath, isNull);
    expect(request.coverBytes, isNull);
    expect(catalog.writes.last.links, _links);
    expect(catalog.writes.last.complete, isTrue);
    expect(catalog.writes.last.archive, isTrue);
    expect((await PublicationBatch.load(file)).ticket!.stage, QueueStage.done);
    expect(locks.first, isTrue);
    expect(locks.last, isFalse);
    await restart();
    await queue.tick();
    expect(hub.client.sent, hasLength(2));
  });

  test(
    'two future slots survive restart, and cancellation stops the second',
    () async {
      final second = await catalog.add('007');
      await queue.refresh();
      final due = now.add(const Duration(hours: 1));
      await enqueue(
        videos: [first, second],
        times: [due, due.add(const Duration(hours: 1))],
        archive: false,
      );
      await restart();
      await queue.tick();
      expect(hub.client.sent, isEmpty);
      now = due;
      await queue.tick();
      expect(hub.client.requests.single.path, first.path);
      expect(catalog.writes.last.archive, isFalse);
      final later = queue.jobs.singleWhere(
        (b) => b.ticket!.video.number == '007',
      );
      await queue.cancel(later.id);
      now = now.add(const Duration(hours: 2));
      await restart();
      await queue.tick();
      expect(hub.client.sent, [youtube]);
    },
  );

  test('custom times keep their video and caption through restart', () async {
    final second = await catalog.add('007');
    final early = now.add(const Duration(hours: 1));
    final late = now.add(const Duration(days: 2, minutes: 5));
    await enqueue(videos: [first, second], times: [late, early]);
    await restart();
    expect(queue.jobs.map((b) => b.ticket!.video.number), ['007', '006']);
    expect(queue.jobs.map((b) => b.ticket!.at), [early, late]);
    now = early;
    await queue.tick();
    expect(hub.client.requests.single.path, second.path);
    expect(hub.client.requests.single.caption, 'Edited caption 007');
    now = late;
    await queue.tick();
    expect(hub.client.requests.last.path, first.path);
    expect(hub.client.requests.last.caption, 'Edited caption 006');
  });

  test('new overlap after review requires a fresh explicit decision', () async {
    final second = await catalog.add('007');
    final third = await catalog.add('008');
    final due = now.add(const Duration(hours: 1));
    final sameMinute = due.add(const Duration(seconds: 25)).toUtc();
    final stale = queue;
    await restart();
    await enqueue(times: [due]);
    final reserved = queue.jobs.single.id;
    queue = stale;
    expect(queue.jobs, isEmpty);
    await expectLater(
      enqueue(
        videos: [second, third],
        times: [due.add(const Duration(minutes: 1)), sameMinute],
        acknowledgedOverlaps: {'unrelated-id'},
      ),
      throwsA(
        isA<ScheduleOverlap>()
            .having((ex) => ex.conflicts.single.id, 'queued id', reserved)
            .having((ex) => ex.toString(), 'message', contains('006'))
            .having((ex) => ex.toString(), 'time', contains('10:00')),
      ),
    );
    expect(queue.error, isNull);
    expect(await PublicationBatch.history(temp.path), hasLength(1));
    await enqueue(
      videos: [second],
      targets: [facebook],
      times: [sameMinute],
      acknowledgedOverlaps: {reserved},
    );
    await restart();
    expect(queue.jobs.where(occupiesSchedule), hasLength(2));
    await expectLater(
      enqueue(videos: [third], times: [due], acknowledgedOverlaps: {reserved}),
      throwsA(
        isA<ScheduleOverlap>().having(
          (ex) => ex.conflicts.single.ticket!.video.number,
          'new conflict',
          '007',
        ),
      ),
    );
    // Acknowledging the minute must never authorize reposting the same video.
    await expectLater(
      enqueue(
        times: [due],
        acknowledgedOverlaps: queue.jobs.map((b) => b.id).toSet(),
      ),
      throwsStateError,
    );
    expect(await PublicationBatch.history(temp.path), hasLength(2));
    expect(hub.client.sent, isEmpty);
  });

  test(
    'cancelled, reviewed and completed videos release their minutes',
    () async {
      final due = now.add(const Duration(hours: 1));
      await enqueue(times: [due]);
      final pending = queue.jobs.single;
      expect(occupiesSchedule(pending), isTrue);
      pending.ticket!.stage = QueueStage.running;
      expect(occupiesSchedule(pending), isTrue);
      pending.ticket!.stage = QueueStage.waiting;
      await queue.cancel(pending.id);
      final second = await catalog.add('007');
      await enqueue(videos: [second], times: [due]);
      final review = queue.jobs.single;
      review.ticket!.stage = QueueStage.review;
      await review.save();
      final third = await catalog.add('008');
      await enqueue(videos: [third], times: [due]);
      final done = queue.jobs.singleWhere(occupiesSchedule);
      done.ticket!.stage = QueueStage.done;
      await done.save();
      await enqueue(times: [due]);
      await restart();
      expect(
        queue.jobs.singleWhere(occupiesSchedule).ticket!.video.number,
        '006',
      );
      expect(hub.client.sent, isEmpty);
    },
  );

  test('skipped videos do not occupy slots or require future times', () async {
    final skipped = [
      for (final n in ['007', '008', '009'])
        await catalog.add(n, links: {youtube: _links[youtube]!}),
    ];
    final next = await catalog.add('010');
    final due = now.add(const Duration(hours: 1));
    await enqueue(times: [due]);
    final slot = due.add(const Duration(minutes: 5));
    await enqueue(videos: [...skipped, next], times: [now, due, slot, slot]);
    expect(queue.jobs.map((b) => b.ticket!.video.number), ['006', '010']);
    expect(queue.jobs.last.ticket!.at, slot);
  });

  test('known links skip only matching platforms, and all-duplicate requests are refused', () async {
    final linked = await catalog.add('007', links: {youtube: _links[youtube]!});
    await queue.refresh();
    await expectLater(enqueue(videos: [linked]), throwsStateError);
    await enqueue(videos: [linked], targets: [youtube, facebook]);
    await queue.tick();
    expect(hub.client.sent, [facebook]);
  });

  test(
    'a second request cannot queue the same video and destination',
    () async {
      await enqueue();
      await expectLater(enqueue(), throwsStateError);
      await queue.tick();
      expect(hub.client.sent, [youtube]);
    },
  );

  test(
    'manual TikTok posting stays outside the queue, including mixed selections',
    () async {
      await expectLater(enqueue(targets: [tiktok]), throwsStateError);
      await expectLater(enqueue(targets: [youtube, tiktok]), throwsStateError);
      expect(await PublicationBatch.history(temp.path), isEmpty);
      expect(hub.client.sent, isEmpty);
    },
  );

  test(
    'a lost response keeps the package for review and blocks automatic replay',
    () async {
      hub.client.lostResponse = facebook;
      await enqueue(targets: [youtube, facebook]);
      final file = queue.jobs.single.file;
      await queue.tick();
      final batch = await PublicationBatch.load(file);
      expect(batch.ticket!.stage, QueueStage.review);
      expect(
        batch.deliveries.singleWhere((d) => d.platform == facebook).state,
        DeliveryState.unknown,
      );
      expect(catalog.writes.last.links, {youtube: _links[youtube]});
      expect(catalog.writes.last.complete, isFalse);
      expect(catalog.writes.last.archive, isFalse);
      await restart();
      await queue.tick();
      await expectLater(enqueue(targets: [facebook]), throwsStateError);
      await queue.retry(batch.id);
      expect(hub.client.sent, unorderedEquals([youtube, facebook]));
      hub.client.lostResponse = null;
      await queue.check(batch.id, _target[facebook]!.id, confirmedAbsent: true);
      await queue.tick();
      expect(hub.client.sent, hasLength(2));
      await queue.retry(batch.id);
      expect(hub.client.sent, unorderedEquals([youtube, facebook, facebook]));
      expect(catalog.writes.last.complete, isTrue);
    },
  );

  test(
    'an explicit retry after reconnect sends only the failed destination',
    () async {
      await enqueue(targets: [youtube, facebook]);
      final batch = queue.jobs.single;
      hub.expired = _page;
      await queue.tick();
      expect(
        (await PublicationBatch.load(batch.file)).ticket!.stage,
        QueueStage.review,
      );
      expect(hub.client.sent, [youtube]);
      hub.expired = null;
      await queue.tick();
      expect(hub.client.sent, [youtube]);
      await queue.retry(batch.id);
      await queue.tick();
      expect(hub.client.sent, [youtube, facebook]);
      expect(catalog.writes.last.complete, isTrue);
    },
  );

  for (final missing in [true, false]) {
    test(
      'scheduled upload stops on ${missing ? "missing file" : "same-size replacement"}',
      () async {
        final due = now.add(const Duration(hours: 1));
        await enqueue(times: [due]);
        final file = queue.jobs.single.file;
        final media = File(first.path);
        if (missing) {
          await media.delete();
        } else {
          await media.writeAsString('999');
        }
        now = due;
        await queue.tick();
        expect(hub.client.sent, isEmpty);
        expect(catalog.writes, isEmpty);
        expect(
          (await PublicationBatch.load(file)).ticket!.stage,
          QueueStage.review,
        );
      },
    );
  }

  test(
    'restart preserves an unconfirmed in-flight submission for review',
    () async {
      await enqueue();
      final batch = queue.jobs.single;
      batch.ticket!.stage = QueueStage.running;
      batch.deliveries.single.state = DeliveryState.uploading;
      await batch.save();
      await restart();
      await queue.tick();
      expect(hub.client.sent, isEmpty);
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
      expect(queue.jobs.single.deliveries.single.state, DeliveryState.unknown);
    },
  );

  test('catalog retry after remote success does not republish', () async {
    await enqueue();
    final batch = queue.jobs.single;
    catalog.failWrite = true;
    await queue.tick();
    final saved = await PublicationBatch.load(batch.file);
    expect(saved.ticket!.stage, QueueStage.review);
    expect(saved.deliveries.single.state, DeliveryState.published);
    catalog.failWrite = false;
    await restart();
    await queue.retry(batch.id);
    await queue.tick();
    expect(hub.client.sent, [youtube]);
    expect(catalog.writes.last.links, {youtube: _links[youtube]});
  });

  test(
    'a missed slot goes to review, and cancel leaves the media intact',
    () async {
      final due = now.add(const Duration(hours: 1));
      await enqueue(times: [due]);
      final job = queue.jobs.single;
      now = due.add(const Duration(hours: 2));
      await queue.tick();
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
      expect(hub.client.sent, isEmpty);
      await queue.cancel(job.id);
      expect(await File(first.path).exists(), isTrue);
      expect(await job.file.exists(), isFalse);
    },
  );

  test(
    'recheck eligibility at send time if a destination was disabled',
    () async {
      await enqueue();
      disabled.add(youtube);
      await queue.tick();
      expect(hub.client.sent, isEmpty);
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
    },
  );

  test(
    'a lost connection cannot redirect an upload to another account',
    () async {
      await enqueue();
      hub.store.accounts.remove(_channel);
      hub.store.accounts.add(
        _channel.copyWith(data: {'channelId': 'different'}),
      );
      await queue.tick();
      expect(hub.client.sent, isEmpty);
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
    },
  );

  test('manual publication history blocks a duplicate and is never queued on restart', () async {
    final legacy = await PublicationBatch.create(
      temp.path,
      [_target[youtube]!],
      (_) => PublishRequest(
        path: first.path,
        caption: 'Manual upload',
        facts: const VideoFacts(
          width: 720,
          height: 1280,
          durationSec: 15,
          bytes: 3,
        ),
      ),
    );
    legacy.deliveries.single.state = DeliveryState.unknown;
    await legacy.save();
    await restart();
    expect(queue.jobs, isEmpty);
    await expectLater(enqueue(), throwsStateError);
    await queue.tick();
    expect(hub.client.sent, isEmpty);
  });

  test('unreadable history blocks uploads without removing evidence', () async {
    await enqueue();
    final damaged = File('${temp.path}/publications/damaged.json');
    await damaged.writeAsString('{');
    await expectLater(queue.tick(), throwsFormatException);
    expect(await damaged.readAsString(), '{');
    expect(hub.client.sent, isEmpty);
  });

  test('repeated ticks while busy and a stale queue snapshot cannot replay a finished job', () async {
    await enqueue();
    final stale = queue;
    await restart();
    await Future.wait([queue.tick(), queue.tick()]);
    await stale.tick();
    expect(hub.client.sent, [youtube]);
    expect(locks, [true, false]);
  });

  test(
    'reject invalid batch slots and repeated packages before saving any jobs',
    () async {
      final second = await catalog.add('007');
      final due = now.add(const Duration(hours: 1));
      await expectLater(
        enqueue(videos: [first, second], times: [due]),
        throwsStateError,
      );
      await expectLater(
        enqueue(videos: [first, second], times: [due, due]),
        throwsStateError,
      );
      await expectLater(
        enqueue(
          videos: [first, second],
          times: [due, due.add(const Duration(seconds: 1)).toUtc()],
        ),
        throwsStateError,
      );
      await expectLater(
        enqueue(videos: [first, second], times: [due, now]),
        throwsStateError,
      );
      await expectLater(enqueue(times: [now]), throwsStateError);
      await expectLater(enqueue(videos: [first, first]), throwsStateError);
      expect(await PublicationBatch.history(temp.path), isEmpty);
    },
  );

  test('CSV link added after scheduling prevents a second upload', () async {
    final due = now.add(const Duration(hours: 1));
    await enqueue(times: [due]);
    catalog.packages[0] = ReadyVideo.fromJson({
      ...first.toJson(),
      'links': {youtube.name: _links[youtube]},
    });
    now = due;
    await queue.tick();
    expect(hub.client.sent, isEmpty);
    expect(queue.jobs.single.ticket!.stage, QueueStage.review);
    expect(catalog.writes, isEmpty);
  });

  test('restart after the publication checkpoint finalizes the job with no new transfer', () async {
    await enqueue();
    final batch = queue.jobs.single;
    batch.ticket!.stage = QueueStage.running;
    batch.deliveries.single
      ..state = DeliveryState.processing
      ..remoteKind = 'published'
      ..remoteId = 'testclip001';
    await batch.save();
    await restart();
    await queue.tick();
    await queue.tick();
    expect(hub.client.sent, isEmpty);
    final saved = await PublicationBatch.load(batch.file);
    expect(saved.ticket!.stage, QueueStage.done);
    expect(saved.deliveries.single.remoteId, 'testclip001');
    expect(saved.deliveries.single.url, _links[youtube]);
    expect(catalog.writes.single.complete, isTrue);
  });

  test('manual and scheduled uploads share the same reservation', () async {
    await enqueue(times: [now.add(const Duration(minutes: 30))]);
    final lease = await PostingLease.acquire(temp.path);
    try {
      await expectLater(PostingLease.acquire(temp.path), throwsStateError);
      await expectLater(
        lease.checkManual(first.path, {youtube}),
        throwsStateError,
      );
      await lease.checkManual(first.path, {facebook});
      await expectLater(queue.tick(), throwsStateError);
    } finally {
      await lease.release();
    }
    expect(hub.client.sent, isEmpty);
    now = now.add(const Duration(minutes: 30));
    await queue.tick();
    expect(hub.client.sent, [youtube]);
  });

  test(
    'changing the linked Instagram account holds the upload for review',
    () async {
      const d = PublishDestination(
        account: _page,
        platform: SocialPlatform.instagram,
      );
      await queue.enqueue(
        videos: [first],
        destinations: [d],
        titles: {},
        captions: {},
        privacy: 'public',
        times: [],
        archive: false,
      );
      hub.store.accounts.remove(_page);
      hub.store.accounts.add(
        _page.copyWith(data: {'pageId': 'page', 'igId': 'other'}),
      );
      await queue.tick();
      expect(queue.jobs.single.ticket!.stage, QueueStage.review);
      expect(hub.client.sent, isEmpty);
      expect(locks, isEmpty);
    },
  );

  test(
    'publish now orders numbered videos even on the same clock tick',
    () async {
      final second = await catalog.add('007');
      await enqueue(videos: [first, second]);
      await restart();
      await queue.tick();
      expect(hub.client.requests.map((r) => r.title), [
        'Edited title 006',
        'Edited title 007',
      ]);
    },
  );
}
