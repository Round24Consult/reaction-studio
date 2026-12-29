import 'package:dio/dio.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import 'cover_image.dart';
import 'cover_upload.dart';
import 'meta_client.dart';
import 'queue_ticket.dart';
import 'social_client.dart';
import 'social_hub.dart';
import 'social_models.dart';
import 'x_client.dart';
import 'youtube_client.dart';

enum DeliveryState {
  waiting,
  uploading,
  processing,
  published,
  draft,
  failed,
  unknown,
}

class Delivery {
  Delivery({
    required this.destinationId,
    required this.connectionId,
    required this.platform,
    required this.label,
    required this.request,
    this.state = DeliveryState.waiting,
    this.error,
    this.remoteId,
    this.remoteKind,
    this.url,
    this.note,
    this.coverSent,
  });
  final String destinationId, connectionId, label;
  final SocialPlatform platform;
  final PublishRequest request;
  DeliveryState state;
  String? error, remoteId, remoteKind, url, note;
  // Null for older publications where only the video status was tracked.
  bool? coverSent;
  bool get hasCover =>
      platform.supportsCover && (request.coverPath?.isNotEmpty ?? false);
  bool get hasCoverTarget =>
      hasCover &&
      (platform == SocialPlatform.youtube ||
          platform == SocialPlatform.facebook) &&
      remoteKind == 'published' &&
      (remoteId?.isNotEmpty ?? false);
  bool get canApplyCover => hasCoverTarget && state == DeliveryState.published;
  double progress = 0;
  bool get hasInstagramContainer =>
      platform == SocialPlatform.instagram &&
      remoteKind == 'container' &&
      remoteId != null &&
      remoteId!.isNotEmpty;
  // Consent to finish a Reel is based on a fresh status check, never a cached note.
  bool instagramReady = false;
  static bool _confirmsPublication(String? kind) =>
      kind == 'published' || kind == 'container-published';
  bool get complete =>
      state == DeliveryState.published || state == DeliveryState.draft;
  Map<String, dynamic> toJson() => {
    'destinationId': destinationId,
    'connectionId': connectionId,
    'platform': platform.name,
    'label': label,
    'state': state.name,
    'error': error,
    'remoteId': remoteId,
    'remoteKind': remoteKind,
    'url': url,
    'note': note,
    'coverSent': coverSent,
    'request': {
      'path': request.path,
      'caption': request.caption,
      'title': request.title,
      'privacy': request.youtubePrivacy,
      'cover': request.coverPath,
      if (hasCover) 'customCover': true,
      'coverAtMs': request.coverAtMs,
      'width': request.facts.width,
      'height': request.facts.height,
      'duration': request.facts.durationSec,
      'bytes': request.facts.bytes,
    },
  };
  factory Delivery.fromJson(Map<String, dynamic> j) {
    final r = j['request'] as Map;
    final platform = SocialPlatform.values.byName(j['platform']);
    // Older export sheets recorded one path for every destination, even
    // though only YouTube was reviewed for a custom image.
    final reviewed =
        platform == SocialPlatform.youtube || r['customCover'] == true;
    var state = DeliveryState.values.byName(j['state']);
    if (state == DeliveryState.uploading || state == DeliveryState.processing) {
      state = _confirmsPublication(j['remoteKind'])
          ? DeliveryState.published
          : DeliveryState.unknown;
    }
    return Delivery(
      destinationId: j['destinationId'],
      connectionId: j['connectionId'],
      platform: platform,
      label: j['label'],
      state: state,
      error: j['error'],
      remoteId: j['remoteId'],
      remoteKind: j['remoteKind'],
      url: j['url'],
      note: j['note'],
      coverSent: j['coverSent'] as bool?,
      request: PublishRequest(
        path: r['path'],
        facts: VideoFacts(
          width: r['width'],
          height: r['height'],
          durationSec: (r['duration'] as num).toDouble(),
          bytes: r['bytes'],
        ),
        caption: r['caption'],
        title: r['title'],
        youtubePrivacy: r['privacy'],
        coverPath: reviewed ? r['cover'] : null,
        coverAtMs: r['coverAtMs'],
      ),
    );
  }
}

class PublicationBatch {
  PublicationBatch({
    required this.id,
    required this.file,
    required this.deliveries,
    this.projectId,
    this.ticket,
  });
  final QueueTicket? ticket;
  final String id;
  final String? projectId;
  final File file;
  final List<Delivery> deliveries;
  bool running = false;
  Future<void> _writes = Future.value();
  static Future<PublicationBatch> create(
    String directory,
    List<PublishDestination> destinations,
    PublishRequest Function(PublishDestination) request, {
    String? projectId,
    QueueTicket? ticket,
  }) async {
    final id = const Uuid().v4();
    final batch = PublicationBatch(
      id: id,
      projectId: projectId,
      ticket: ticket,
      file: File('$directory/publications/$id.json'),
      deliveries: [
        for (final d in destinations)
          Delivery(
            destinationId: d.id,
            connectionId: d.account.connectionId,
            platform: d.platform,
            label: d.label,
            request: request(d),
          ),
      ],
    );
    await batch.save();
    return batch;
  }

  static Future<PublicationBatch> load(File file) async {
    final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return PublicationBatch(
      id: j['id'],
      projectId: j['projectId'],
      ticket: j['queue'] == null ? null : QueueTicket.fromJson(j['queue']),
      file: file,
      deliveries: [
        for (final d in j['deliveries'])
          Delivery.fromJson(Map<String, dynamic>.from(d)),
      ],
    );
  }

  static Future<List<PublicationBatch>> history(
    String directory, {
    bool strict = false,
  }) async {
    final dir = Directory('$directory/publications');
    if (!await dir.exists()) return [];
    final files = await dir
        .list()
        .where((f) => f is File && f.path.endsWith('.json'))
        .cast<File>()
        .toList();
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    final batches = <PublicationBatch>[];
    for (final f in files) {
      try {
        batches.add(await load(f));
      } catch (_) {
        if (strict) {
          throw const FormatException(
            'Cannot check publishing history. Repair the unreadable publication file before queuing uploads.',
          );
        }
        /* Leave corrupt evidence intact. */
      }
    }
    return batches;
  }

  Future<void> save() {
    final snapshot = jsonEncode({
      'version': 1,
      'projectId': projectId,
      if (ticket != null) 'queue': ticket!.toJson(),
      'id': id,
      'deliveries': deliveries.map((d) => d.toJson()).toList(),
    });
    final write = _writes.then((_) async {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(snapshot, flush: true);
      await temp.rename(file.path);
    });
    _writes = write.catchError((_) {});
    return write;
  }

  Future<void> reconcile(SocialHub hub, Delivery d) async {
    if (running ||
        !deliveries.contains(d) ||
        d.state != DeliveryState.unknown ||
        d.remoteId == null) {
      return;
    }
    d.instagramReady = false;
    final connections = await hub.store.connections();
    final stored = connections
        .where((a) => a.connectionId == d.connectionId)
        .firstOrNull;
    if (stored == null) {
      throw SocialException('Reconnect this account to check its status.');
    }
    final account = await hub.fresh(stored);
    final client = hub.clients[account.service]!;
    if (d.hasInstagramContainer) {
      try {
        final status = await (client as MetaClient).instagramStatus(
          account,
          d.remoteId!,
        );
        d.error = null;
        if (status == 'PUBLISHED') {
          d.state = DeliveryState.published;
          d.remoteKind = 'container-published';
          d.note = 'Instagram confirmed publication.';
        } else if (status == 'FINISHED') {
          d.instagramReady = true;
          d.note = 'Ready to publish. Instagram has your video.';
        } else {
          d.note =
              'Instagram is processing the video. Check again in a minute.';
        }
      } on InstagramContainerFailure catch (e) {
        d.state = DeliveryState.failed;
        d.note = null;
        d.error = e.message;
      }
    } else if (d.platform == SocialPlatform.tiktok &&
        d.remoteKind == 'tiktok-upload') {
      final r = await client.http.post<Map<String, dynamic>>(
        'https://open.tiktokapis.com/v2/post/publish/status/fetch/',
        data: {'publish_id': d.remoteId},
        options: Options(
          headers: {'Authorization': 'Bearer ${account.str('accessToken')}'},
        ),
      );
      final status = r.data?['data']?['status'];
      if (status == 'SEND_TO_USER_INBOX') {
        d.state = DeliveryState.draft;
        d.note = 'In your TikTok inbox. Finish posting in TikTok.';
      } else if (status == 'PUBLISH_COMPLETE') {
        d.state = DeliveryState.published;
        d.note = 'TikTok confirmed publication.';
      } else if (status == 'FAILED') {
        d.state = DeliveryState.failed;
        d.error = 'TikTok refused this upload.';
      } else {
        d.note = 'TikTok status: ${status ?? 'not confirmed'}';
      }
    } else {
      d.note = 'The provider did not return enough information to reconcile this upload. Check the destination before retrying.';
    }
    await save();
  }

  Future<void> run(SocialHub hub, void Function() changed) =>
      _run(hub, changed);

  // Read once before sending. The file can move or change while a platform processes
  // the video. Only the JPEG that was reviewed is eligible for this request.
  Future<Uint8List?> _queueCover(Delivery d) async {
    final t = ticket;
    if (t == null || !d.hasCover) {
      return null;
    }
    final bytes = await t.video.readCover(videoPath: t.videoPath);
    if (bytes == null) {
      throw SocialException(
        'Restore the reviewed video_cover.jpg for video ${t.video.number}.',
      );
    }
    return bytes;
  }

  /// Use the original channel and video ID. Never enqueue a new video upload.
  Future<void> applyCover(SocialHub hub, Delivery d) async {
    if (running || !deliveries.contains(d) || !d.canApplyCover) {
      throw SocialException(
        'Select a published YouTube or Facebook video with a saved cover.',
      );
    }
    running = true;
    try {
      final cover = await _queueCover(d);
      final accounts = await hub.store.connections();
      final stored = accounts
          .where(
            (a) =>
                a.service == d.platform.service &&
                a.connectionId == d.connectionId,
          )
          .firstOrNull;
      if (stored == null) {
        throw SocialException(
          'Reconnect the original ${d.platform.label} account in Settings.',
        );
      }
      final account = await hub.fresh(stored);
      final client = hub.clients[d.platform.service]!;
      final String? warning;
      if (d.platform == SocialPlatform.facebook) {
        final bytes = cover ?? await readCoverJpeg(d.request.coverPath!);
        if (bytes == null) {
          throw SocialException('Restore the original JPEG cover.');
        }
        warning = await (client as MetaClient).applyFacebookCover(
          account,
          d.remoteId!,
          bytes,
        );
      } else {
        warning = await (client as YouTubeClient).applyThumbnail(
          account,
          d.remoteId!,
          d.request,
          reviewedBytes: cover,
        );
      }
      d.coverSent = warning == null;
      d.error = null;
      final notes = [
        if (d.platform == SocialPlatform.youtube &&
            d.request.youtubePrivacy != 'public')
          'Uploaded as ${d.request.youtubePrivacy}.',
        ?warning,
      ];
      d.note = notes.isEmpty ? null : notes.join(' ');
      await save();
    } finally {
      running = false;
    }
  }

  /// Only called after the user opts to publish this previously uploaded Reel.
  Future<void> finishInstagram(SocialHub hub, Delivery d) async {
    if (running ||
        !deliveries.contains(d) ||
        d.state != DeliveryState.unknown ||
        !d.hasInstagramContainer ||
        !d.instagramReady) {
      throw SocialException(
        'Check the Instagram upload status before publishing.',
      );
    }
    d.instagramReady = false;
    await _run(hub, () {}, existingReel: d);
  }

  Future<void> _run(
    SocialHub hub,
    void Function() changed, {
    Delivery? existingReel,
  }) async {
    if (running) return;
    running = true;
    final refreshed = <String, Future<SocialAccount>>{};
    final List<SocialAccount> accounts;
    try {
      accounts = await hub.store.connections();
    } catch (_) {
      running = false;
      rethrow;
    }
    var cursor = 0;
    final pending = existingReel != null
        ? [existingReel]
        : deliveries
              .where(
                (d) =>
                    d.state == DeliveryState.waiting ||
                    d.state == DeliveryState.failed,
              )
              .toList();
    Future<void> worker() async {
      while (cursor < pending.length) {
        final d = pending[cursor++];
        bool submitted = false;
        try {
          final cover = existingReel == null ? await _queueCover(d) : null;
          if (existingReel == null) {
            if (!await File(d.request.path).exists() ||
                await File(d.request.path).length() != d.request.facts.bytes) {
              throw SocialException(
                'The export is missing or changed. Export again.',
              );
            }
            final plan = planFor(d.platform, d.request.facts);
            if (!plan.ok) throw SocialException(plan.problem!);
            if (d.platform == SocialPlatform.x &&
                XClient.length(d.request.caption) > XClient.maxLength) {
              throw SocialException('Shorten the X caption before posting.');
            }
          }
          final stored = accounts
              .where((a) => a.connectionId == d.connectionId)
              .firstOrNull;
          if (stored == null) {
            throw SocialException('Reconnect this account in Settings.');
          }
          final account = await refreshed.putIfAbsent(
            d.connectionId,
            () => hub.fresh(stored),
          );
          d.state = existingReel == null
              ? DeliveryState.uploading
              : DeliveryState.processing;
          d.error = null;
          d.note = null;
          d.progress = 0;
          if (existingReel == null) {
            d.coverSent = null;
            d.remoteKind = null;
            d.remoteId = null;
          }
          await save();
          changed();
          submitted = true;
          final r = d.request;
          final request = PublishRequest(
            path: r.path,
            facts: r.facts,
            caption: r.caption,
            title: r.title,
            youtubePrivacy: r.youtubePrivacy,
            coverPath: r.coverPath,
            coverBytes: cover,
            coverAtMs: r.coverAtMs,
            checkpoint: (kind, id) async {
              d.remoteKind = kind;
              d.remoteId = id;
              if (d.hasCoverTarget) {
                // Recover the published video even if the app quits mid-cover.
                d.state = DeliveryState.processing;
                d.coverSent = false;
              }
              await save();
              if (d.hasCoverTarget) changed();
            },
          );
          final client = hub.clients[account.service]!;
          final outcome = existingReel != null
              ? await (client as MetaClient).finishInstagram(
                  account,
                  d.remoteId!,
                  request,
                )
              : await client.publishWithCover(d.platform, account, request, (
                  p,
                ) {
                  d.progress = p;
                  d.state = p >= .999
                      ? DeliveryState.processing
                      : DeliveryState.uploading;
                  changed();
                });
          d.remoteId = outcome.id ?? d.remoteId;
          d.url = outcome.url;
          d.note = outcome.note;
          if (existingReel == null && d.hasCover) {
            d.coverSent = outcome.coverWarning == null;
          }
          d.state = !outcome.confirmed
              ? DeliveryState.unknown
              : outcome.draft
              ? DeliveryState.draft
              : DeliveryState.published;
          await save();
          changed();
        } catch (e) {
          if (Delivery._confirmsPublication(d.remoteKind)) {
            d.state = DeliveryState.published;
          } else if (e is InstagramContainerFailure ||
              (!submitted && existingReel == null)) {
            d.state = DeliveryState.failed;
          } else {
            d.state = DeliveryState.unknown;
          }
          d.note = null;
          d.error = '$e';
          await save();
          changed();
        }
      }
    }

    try {
      await Future.wait([worker(), worker()]);
    } finally {
      running = false;
      changed();
    }
  }
}
