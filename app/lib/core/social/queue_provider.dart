import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:wakelock_plus/wakelock_plus.dart';

import '../features.dart';
import '../providers.dart';
import 'posting_lease.dart';
import 'publishing_queue.dart';
import 'queue_catalog.dart';
import 'social_models.dart';

final manualPostingLeaseProvider = Provider<Future<PostingLease> Function()>(
  (ref) =>
      () => PostingLease.acquire(ref.read(appPathsProvider).documents),
);

final publishingQueueProvider = Provider<PublishingQueue>((ref) {
  final ready = p.join(
    Platform.environment['HOME']!,
    'Documents',
    'Ejeh Daily branding',
    '04 Ready to Post',
  );
  final queue = PublishingQueue(
    documents: ref.read(appPathsProvider).documents,
    catalog: QueueCatalog(ready),
    hub: () => ref.read(socialHubProvider),
    enabled: (platform) => ref.read(featureFlagsProvider).posts(platform),
    queueEnabled: () =>
        ref.read(featureFlagsProvider).on(AppFeature.queueEnabled),
    scheduleEnabled: () =>
        ref.read(featureFlagsProvider).on(AppFeature.queueSchedule),
    coversEnabled: () =>
        ref.read(featureFlagsProvider).on(AppFeature.postCovers),
    archiveEnabled: () =>
        ref.read(featureFlagsProvider).on(AppFeature.queueArchive),
    refreshFlags: () => ref.read(featureFlagsProvider.notifier).refresh(),
    probe: (path) async {
      final info = await ref.read(composerProvider).probe(path);
      return VideoFacts(
        width: info.width,
        height: info.height,
        durationSec: info.durationSec,
        bytes: await File(path).length(),
      );
    },
    awake: (active) async {
      try {
        await const MethodChannel('reaction_studio/desktop_capture')
            .invokeMethod<void>('publishing', {'active': active});
      } finally {
        await WakelockPlus.toggle(enable: active);
      }
    },
  );
  ref.onDispose(queue.dispose);
  return queue;
});
