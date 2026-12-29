import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'posting_lease.dart';
import 'publication_batch.dart';
import 'queue_catalog.dart';
import 'queue_ticket.dart';
import 'social_client.dart';
import 'social_hub.dart';
import 'social_models.dart';
import 'x_client.dart';

/// Match the local day and minute shown in the scheduler, even for UTC input.
DateTime scheduleMinute(DateTime at) {
  final d = at.toLocal();
  return DateTime(d.year, d.month, d.day, d.hour, d.minute);
}

bool occupiesSchedule(PublicationBatch batch) {
  final t = batch.ticket;
  return t != null &&
      t.scheduled &&
      (t.stage == QueueStage.waiting || t.stage == QueueStage.running);
}

/// The caller can ask for confirmation without holding the posting lock.
class ScheduleOverlap implements Exception {
  ScheduleOverlap(List<PublicationBatch> conflicts)
    : conflicts = List.unmodifiable(conflicts);

  final List<PublicationBatch> conflicts;

  @override
  String toString() => conflicts
      .map((batch) {
        final t = batch.ticket!;
        final minute = t.at.toLocal().toIso8601String().substring(0, 16);
        return 'Video ${t.video.number} is already scheduled for ${minute.replaceFirst('T', ' at ')}.';
      })
      .join(' ');
}

/// One queue entry per video. PublicationBatch owns the individual upload
/// checkpoints. Only explicitly reviewed entries can run on a timer.
class PublishingQueue extends ChangeNotifier {
  PublishingQueue({
    required this.documents,
    required this.catalog,
    required this.hub,
    required this.probe,
    required this.enabled,
    this.queueEnabled,
    this.scheduleEnabled,
    this.archiveEnabled,
    this.coversEnabled,
    this.refreshFlags,
    DateTime Function()? clock,
    this.awake,
  }) : clock = clock ?? DateTime.now;

  final String documents;
  final QueueCatalog catalog;
  final SocialHub Function() hub;
  final Future<VideoFacts> Function(String path) probe;
  final bool Function(SocialPlatform) enabled;
  final bool Function()? queueEnabled, scheduleEnabled, archiveEnabled;
  final bool Function()? coversEnabled;
  bool get useCovers => coversEnabled?.call() ?? true;
  final Future<void> Function()? refreshFlags;
  final DateTime Function() clock;
  final Future<void> Function(bool)? awake;
  List<ReadyVideo> videos = [];
  List<PublicationBatch> _history = [];
  List<PublicationBatch> get jobs =>
      _history.where((b) => b.ticket != null).toList()..sort((a, b) {
        final byTime = a.ticket!.at.compareTo(b.ticket!.at);
        return byTime != 0
            ? byTime
            : int.parse(a.ticket!.video.number)
                  .compareTo(int.parse(b.ticket!.video.number));
      });
  String? error;
  String? activeId;
  bool busy = false, loaded = false;
  bool _closed = false;
  bool _historyReady = false;
  Timer? _timer;
  DateTime? _pausedUntil;

  bool _allowed(bool scheduled) =>
      (queueEnabled?.call() ?? true) &&
      (!scheduled || (scheduleEnabled?.call() ?? true));

  void _requireEnabled({required bool scheduled, bool archive = false}) {
    if (!_allowed(scheduled)) {
      throw StateError('Publishing is paused for this queue entry.');
    }
    if (archive && archiveEnabled?.call() == false) {
      throw StateError(
        'Archiving is disabled. Turn off Archive after posting.',
      );
    }
  }

  void _changed() {
    if (!_closed) notifyListeners();
  }

  /// On app launch do not access Documents or Keychain unless work is due.
  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _wake());
    _wake(initial: true);
  }

  Future<void> _wake({bool initial = false}) async {
    if (busy || _closed) return;
    try {
      if (initial || !_historyReady || jobs.any(_due)) await tick();
    } catch (_) {
      // Surface the error in the queue. Never infer that a failed call is safe to repeat.
    }
  }

  bool _due(PublicationBatch b) {
    final t = b.ticket!;
    return t.stage == QueueStage.running ||
        (t.stage == QueueStage.waiting && !t.at.isAfter(clock()));
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    super.dispose();
  }

  /// Reload after acquiring the process lock. A second window/process must
  /// never publish based on a stale copy of a previously waiting batch.
  Future<void> _locked(
    Future<void> Function() body, {
    bool silent = false,
  }) async {
    if (busy || _closed) {
      throw StateError('The queue is busy. Try again shortly.');
    }
    busy = true;
    if (!silent) _changed();
    PostingLease? lease;
    _historyReady = false;
    try {
      lease = await PostingLease.acquire(documents);
      _history = await PublicationBatch.history(documents, strict: true);
      _historyReady = true;
      error = null;
      await body();
    } on ScheduleOverlap {
      // An overlap is a review decision. It must not disable further scheduling.
      rethrow;
    } catch (e) {
      error = e.toString();
      rethrow;
    } finally {
      try {
        await lease?.release();
      } finally {
        busy = false;
        activeId = null;
        _changed();
      }
    }
  }

  Future<void> _scan() async {
    videos = await catalog.scan();
    loaded = true;
  }

  Future<void> refresh() => _locked(_scan, silent: loaded);

  bool _matches(PublicationBatch b, ReadyVideo v) {
    final item = b.ticket?.video;
    if (item != null) {
      return item.sourceId == v.sourceId || item.sha256 == v.sha256;
    }
    return b.deliveries.any(
      (d) =>
          p.equals(d.request.path, v.path) ||
          (d.request.title.trim().isNotEmpty &&
              d.request.title.trim().toLowerCase() ==
                  v.title.trim().toLowerCase()),
    );
  }

  Set<SocialPlatform> _blocked(ReadyVideo v, {String? except}) => {
    for (final e in v.links.entries)
      if (e.value.isNotEmpty) e.key,
    for (final b in _history)
      if (b.id != except && _matches(b, v))
        for (final d in b.deliveries)
          if (b.ticket != null || d.state != DeliveryState.failed) d.platform,
  };

  Map<String, Set<String>> blockedFor(
    List<ReadyVideo> items,
    List<PublishDestination> destinations,
  ) => {
    for (final v in items)
      v.sourceId: {
        for (final d in destinations)
          if (v.published || _blocked(v).contains(d.platform)) d.id,
      },
  };

  static bool _pending(Delivery d) =>
      d.state == DeliveryState.waiting || d.state == DeliveryState.failed;

  void _checkText(
    SocialPlatform platform,
    String title,
    String caption,
    String privacy,
  ) {
    if (platform == SocialPlatform.tiktok || !enabled(platform)) {
      throw StateError('${platform.label} is unavailable in this queue.');
    }
    if (platform == SocialPlatform.youtube &&
        (title.trim().isEmpty ||
            title.length > 100 ||
            !{'public', 'unlisted', 'private'}.contains(privacy))) {
      throw StateError('Check the YouTube title and visibility.');
    }
    if (platform == SocialPlatform.x &&
        XClient.length(caption) > XClient.maxLength) {
      throw StateError('Shorten the X caption.');
    }
  }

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
  }) => _locked(() async {
    _requireEnabled(scheduled: times.isNotEmpty, archive: archive);
    if (videos.isEmpty ||
        destinations.isEmpty ||
        destinations.map((d) => d.platform).toSet().length !=
            destinations.length ||
        videos.map((v) => v.sourceId).toSet().length != videos.length ||
        videos.map((v) => v.sha256).toSet().length != videos.length ||
        destinations.any(
          (d) =>
              d.platform == SocialPlatform.tiktok ||
              !d.account.covers(d.platform) ||
              !enabled(d.platform),
        )) {
      throw StateError(
        'Select distinct videos and one connected account per platform.',
      );
    }
    final now = clock();
    if (times.isNotEmpty && times.length != videos.length) {
      throw StateError('Choose one time for each video.');
    }
    final plans =
        <
          ({
            QueueTicket ticket,
            List<PublishDestination> targets,
            PublishRequest Function(PublishDestination) request,
          })
        >[];
    for (final (index, input) in videos.indexed) {
      final video = await catalog.verify(input);
      if (video.published || jobs.any((b) => _matches(b, video))) {
        throw StateError('${video.number} is already queued or published.');
      }
      final blocked = _blocked(video);
      final targets = destinations
          .where((d) => !blocked.contains(d.platform))
          .toList();
      if (targets.isEmpty) continue;
      final includeCover =
          useCovers && targets.any((d) => d.platform.supportsCover);
      if (includeCover && video.coverSha256 != input.coverSha256) {
        throw StateError(
          'The cover for ${video.number} changed. Refresh and review it again.',
        );
      }
      final facts = await probe(video.path);
      final title = titles[video.sourceId]?.trim() ?? video.title;
      final copy = <SocialPlatform, String>{};
      for (final d in targets) {
        final caption =
            (platformCaptions[video.sourceId]?[d.platform] ??
                    video.platformCopy[d.platform] ??
                    captions[video.sourceId] ??
                    video.description)
                .trim();
        if (video.platformCopy.isNotEmpty && caption.isEmpty) {
          throw StateError('Enter a caption for ${d.platform.label}.');
        }
        copy[d.platform] = caption;
        _checkText(d.platform, title, caption, privacy);
        final plan = planFor(d.platform, facts);
        if (!plan.ok) throw StateError('${video.number} · ${plan.problem}');
      }
      plans.add((
        ticket: QueueTicket(
          video: video,
          at: times.isEmpty ? now : times[index],
          scheduled: times.isNotEmpty,
          instagramId: targets
              .where((d) => d.platform == SocialPlatform.instagram)
              .firstOrNull
              ?.account
              .str('igId'),
          archive: archive,
        ),
        targets: targets,
        request: (d) => PublishRequest(
          path: video.path,
          coverPath: includeCover && d.platform.supportsCover
              ? video.coverPath
              : null,
          facts: facts,
          caption: copy[d.platform]!,
          title: title,
          youtubePrivacy: privacy,
        ),
      ));
    }
    if (plans.isEmpty) {
      throw StateError(
        'All selected destinations already have a post or pending upload.',
      );
    }
    if (times.isNotEmpty) {
      // Only eligible videos occupy slots. Verification can be slow, so check
      // the clock again before saving anything. Keep the input pairing intact.
      final minutes = {
        for (final plan in plans) scheduleMinute(plan.ticket.at),
      };
      final checkedAt = clock();
      if (minutes.length != plans.length ||
          minutes.any((at) => !at.isAfter(checkedAt))) {
        throw StateError('Choose a different future minute for each video.');
      }
      final conflicts = [
        for (final b in jobs)
          if (occupiesSchedule(b) &&
              !acknowledgedOverlaps.contains(b.id) &&
              minutes.contains(scheduleMinute(b.ticket!.at)))
            b,
      ];
      if (conflicts.isNotEmpty) throw ScheduleOverlap(conflicts);
    }
    // A background refresh can change the switches during package verification.
    _requireEnabled(scheduled: times.isNotEmpty, archive: archive);
    final created = <PublicationBatch>[];
    try {
      for (final plan in plans) {
        created.add(
          await PublicationBatch.create(
            documents,
            plan.targets,
            plan.request,
            ticket: plan.ticket,
          ),
        );
      }
    } catch (_) {
      for (final batch in created) {
        await batch.file.delete();
      }
      rethrow;
    }
    _history.addAll(created);
  });

  PublicationBatch _job(String id) => jobs.firstWhere(
    (b) => b.id == id,
    orElse: () => throw StateError('This entry is no longer in the queue.'),
  );

  Future<void> cancel(String id) => _locked(() async {
    final b = _job(id);
    if (b.ticket!.stage == QueueStage.running ||
        b.deliveries.any((d) => !_pending(d) || d.remoteId != null)) {
      throw StateError('This upload has already started.');
    }
    await b.file.delete();
    _history.remove(b);
  });

  Future<void> tick() async {
    if (busy || _closed) return;
    await _locked(() async {
      final due = jobs.where(_due).toList();
      if (due.isEmpty) return;
      // Refresh once for a due group, including jobs found on first launch.
      // While paused, poll less often than the 15-second timer. Refresh again
      // immediately if a foreground refresh re-enables any waiting job.
      if (_pausedUntil == null ||
          !clock().isBefore(_pausedUntil!) ||
          due.any((b) => _allowed(b.ticket!.scheduled))) {
        // The feature notifier retains its cached switches when offline.
        await refreshFlags?.call();
        if (_closed) return;
        _pausedUntil = due.any((b) => !_allowed(b.ticket!.scheduled))
            ? clock().add(const Duration(minutes: 1))
            : null;
      }
      for (final b in due) {
        if (_closed) break;
        final t = b.ticket!;
        if (!_allowed(t.scheduled)) continue;
        if (t.stage == QueueStage.running ||
            b.deliveries.any((d) => d.state != DeliveryState.waiting)) {
          await _sync(
            b,
            problem:
                'Upload interrupted. Check the saved results before retrying.',
          );
        } else if (t.scheduled &&
            clock().difference(t.at) > const Duration(minutes: 15)) {
          t.stage = QueueStage.review;
          t.problem =
              'Missed this slot. Publish now or cancel and schedule again.';
          await b.save();
        } else {
          await _send(b);
        }
      }
      if (loaded && activeId != null) await _scan();
    }, silent: true);
  }

  Future<void> retry(String id) => _locked(() async {
    final b = _job(id);
    _requireEnabled(scheduled: b.ticket!.scheduled);
    if (b.ticket!.stage != QueueStage.review) {
      throw StateError('This job is not waiting for review.');
    }
    if (b.deliveries.any(_pending)) {
      await _send(b);
    } else {
      await _sync(b);
    }
    await _scan();
  });

  /// A late thumbnail failure never warrants another video upload.
  Future<void> retryCover(String id, String destination) => _locked(() async {
    final batch = _job(id);
    _requireEnabled(scheduled: batch.ticket!.scheduled);
    final d = batch.deliveries.singleWhere(
      (d) => d.destinationId == destination,
    );
    if (!d.canApplyCover ||
        d.coverSent != false ||
        !useCovers ||
        !enabled(d.platform)) {
      throw StateError('This upload has no cover available for retry.');
    }
    await batch.applyCover(hub(), d);
  });

  /// Only re-enable an ambiguous attempt after the user checked the account.
  /// Existing Instagram containers must be reconciled, never blindly uploaded again.
  Future<void> check(
    String id,
    String destination, {
    bool confirmedAbsent = false,
    bool finish = false,
  }) => _locked(() async {
    final b = _job(id);
    if (finish) _requireEnabled(scheduled: b.ticket!.scheduled);
    final d = b.deliveries.singleWhere((e) => e.destinationId == destination);
    if (d.state != DeliveryState.unknown ||
        b.ticket!.stage != QueueStage.review) {
      throw StateError('This destination no longer needs a status check.');
    }
    if (d.hasInstagramContainer) {
      await b.reconcile(hub(), d);
      if (finish && d.instagramReady) {
        await _send(b, reel: d);
        await _scan();
        return;
      }
    } else if (confirmedAbsent) {
      d.state = DeliveryState.failed;
      d.error = 'Confirmed absent. Ready to retry.';
      await b.save();
    }
    await _sync(b);
    await _scan();
  });

  Future<void> _send(PublicationBatch b, {Delivery? reel}) async {
    final t = b.ticket!;
    activeId = b.id;
    _changed();
    String? problem;
    var activated = false;
    try {
      final video = await catalog.verify(t.video);
      if (reel == null &&
          b.deliveries.any(
            (d) =>
                _pending(d) &&
                d.hasCover &&
                (d.request.coverPath != t.video.coverPath ||
                    video.coverSha256 != t.video.coverSha256),
          )) {
        throw StateError(
          'The reviewed cover for ${video.number} is missing or changed. Restore it or reschedule.',
        );
      }
      if (reel == null &&
          !useCovers &&
          b.deliveries.any((d) => _pending(d) && d.hasCover)) {
        throw StateError(
          'Custom video covers are disabled. Enable them or review the schedule again.',
        );
      }
      final denied = _blocked(video, except: b.id);
      if (video.published ||
          b.deliveries.isEmpty ||
          b.deliveries.any(
            (d) =>
                d.platform == SocialPlatform.tiktok ||
                !p.equals(d.request.path, video.path),
          )) {
        throw StateError('The package is no longer eligible for this upload.');
      }
      final service = hub();
      final accounts = await service.store.connections();
      for (final d in reel == null ? b.deliveries.where(_pending) : [reel]) {
        if (denied.contains(d.platform)) {
          throw StateError(
            '${d.platform.label} already has a post or an unconfirmed upload.',
          );
        }
        _checkText(
          d.platform,
          d.request.title,
          d.request.caption,
          d.request.youtubePrivacy,
        );
        if (!accounts.any(
          (a) =>
              a.connectionId == d.connectionId &&
              a.covers(d.platform) &&
              (d.platform != SocialPlatform.instagram ||
                  a.str('igId') == t.instagramId),
        )) {
          throw StateError('Reconnect ${d.label} in Settings.');
        }
      }
      _requireEnabled(scheduled: t.scheduled);
      t.stage = QueueStage.running;
      t.problem = null;
      await b.save();
      activated = true;
      await awake?.call(true);
      _changed();
      _requireEnabled(scheduled: t.scheduled);
      if (reel == null) {
        await b.run(service, _changed);
      } else {
        await b.finishInstagram(service, reel);
      }
    } catch (e) {
      problem = e.toString();
    } finally {
      try {
        if (activated) await awake?.call(false);
      } catch (e) {
        problem ??= e.toString();
      }
    }
    await _sync(b, problem: problem);
  }

  Future<void> _sync(PublicationBatch b, {String? problem}) async {
    final t = b.ticket!;
    final allDone =
        b.deliveries.isNotEmpty &&
        b.deliveries.every((d) => d.state == DeliveryState.published);
    t.stage = QueueStage.review;
    t.problem = problem;
    // A crash can leave a confirmed post ID but no URL in the final snapshot.
    for (final d in b.deliveries) {
      final id = d.remoteId;
      if (d.state != DeliveryState.published ||
          d.remoteKind != 'published' ||
          id == null ||
          d.url != null ||
          !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
        continue;
      }
      final kind = planFor(d.platform, d.request.facts).kind;
      d.url = switch (d.platform) {
        SocialPlatform.youtube =>
          kind == 'Short'
              ? 'https://youtube.com/shorts/$id'
              : 'https://youtu.be/$id',
        SocialPlatform.x => 'https://x.com/i/web/status/$id',
        SocialPlatform.facebook when kind == 'Reel' =>
          'https://www.facebook.com/reel/$id',
        _ => null,
      };
    }
    final links = {
      for (final d in b.deliveries)
        if (d.state == DeliveryState.published && d.url?.isNotEmpty == true)
          d.platform: d.url!,
    };
    try {
      if (allDone || links.isNotEmpty) {
        // Persist the actual destination so previews and cover retries still
        // resolve the ready package if archiving was disabled after review.
        if (allDone && archiveEnabled?.call() == false) t.archive = false;
        await catalog.record(
          t.video,
          links,
          complete: allDone,
          archive: allDone && t.archive,
        );
      }
      if (allDone) {
        t.stage = QueueStage.done;
        t.problem = null;
      }
    } catch (e) {
      t.problem = 'Could not save the posting results. $e';
    }
    await b.save();
    _changed();
  }
}
