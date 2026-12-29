import 'dart:io';

import 'package:path/path.dart' as p;

import 'publication_batch.dart';
import 'social_models.dart';

/// The editor and queue use the same upload clients, token refresh and
/// close-window guard. File locks alone don't serialize callers in one process.
class PostingLease {
  PostingLease._(this.file);
  final RandomAccessFile file;
  static final _held = <String>{};

  static Future<PostingLease> acquire(String documents) async {
    final path = p.join(documents, 'posting.lock');
    if (!_held.add(path)) {
      throw StateError(
        'Publishing is busy. Wait for the current operation to finish.',
      );
    }
    RandomAccessFile? file;
    try {
      file = await File(path).open(mode: FileMode.append);
      await file.lock(FileLock.exclusive);
      return PostingLease._(file);
    } catch (_) {
      _held.remove(path);
      await file?.close();
      rethrow;
    }
  }

  Future<void> checkManual(
    String videoPath,
    Set<SocialPlatform> targets,
  ) async {
    final history = await PublicationBatch.history(
      p.dirname(file.path),
      strict: true,
    );
    for (final b in history) {
      final t = b.ticket;
      if (t != null &&
          p.equals(t.video.path, videoPath) &&
          b.deliveries.any((d) => targets.contains(d.platform))) {
        throw StateError(
          'Video ${t.video.number} is already in the publishing queue. Check its results there.',
        );
      }
    }
  }

  Future<void> release() async {
    try {
      await file.close();
    } finally {
      _held.remove(file.path);
    }
  }
}
