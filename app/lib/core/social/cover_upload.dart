import 'dart:io';

import 'cover_image.dart';
import 'social_client.dart';
import 'social_models.dart';

/// Used by both direct exports and persistent batches. The queue supplies
/// verified bytes. A manual export has only its local JPEG path.
extension CoverUpload on SocialClient {
  Future<PublishOutcome> publishWithCover(
    SocialPlatform platform,
    SocialAccount account,
    PublishRequest request,
    void Function(double) onProgress,
  ) async {
    final path = request.coverPath;
    if (!platform.supportsCover || platform == SocialPlatform.youtube || path == null || path.isEmpty) {
      return publish(platform, account, request, onProgress);
    }

    var bytes = request.coverBytes;
    try {
      bytes ??= await readCoverJpeg(path);
    } on FileSystemException {
      // A missing manual cover must not block a video upload.
    }
    String? warning;
    String? link;
    if (bytes == null) {
      warning = 'Could not read the cover. Use a JPEG up to 2 MB.';
    } else if (platform == SocialPlatform.instagram) {
      try {
        link = await server.stageCover(bytes);
      } on Exception {
        warning = 'Instagram will use a video frame. Check the public HTTPS server and its cover settings.';
      }
    }
    final upload = PublishRequest(
      path: request.path,
      facts: request.facts,
      caption: request.caption,
      title: request.title,
      youtubePrivacy: request.youtubePrivacy,
      coverPath: warning == null ? path : null,
      coverAtMs: request.coverAtMs,
      coverBytes: warning == null ? bytes : null,
      coverUrl: link,
      checkpoint: request.checkpoint,
    );
    final result = await publish(platform, account, upload, onProgress);
    // On an interrupted upload Meta may still be fetching the image. Let it
    // expire in that case. A confirmed Reel can release it immediately.
    if (link != null && result.confirmed) {
      try {
        await server.removeCover(link);
      } on Exception {
        // The server enforces expiry even when deletion fails.
      }
    }
    if (warning == null) return result;
    return PublishOutcome(
      url: result.url,
      id: result.id,
      confirmed: result.confirmed,
      draft: result.draft,
      note: [if (result.note != null) result.note, warning].join(' '),
      coverWarning: warning,
    );
  }
}
