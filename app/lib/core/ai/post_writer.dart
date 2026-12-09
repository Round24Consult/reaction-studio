import 'package:flutter/services.dart';
import 'package:reaction_composer/reaction_composer.dart';

import 'ai_errors.dart';
import 'claude_client.dart';

/// Who can write a post's text here: Apple Intelligence on the iPhone (free, private) or
/// Claude with your key.
enum PostWriterChoice { onDevice, claude, none }

/// Writes a post's title, caption and hashtags from what was said: on the iPhone when Apple
/// Intelligence can, otherwise with Claude if you've added a key.
class PostWriter {
  PostWriter(this.composer, this.claude);

  final ReactionComposer composer;
  final ClaudeClient claude;

  /// Which writer would be used now, given the Claude key (or null).
  Future<PostWriterChoice> choose(String? claudeKey) async {
    final status = await composer.postWriterStatus().catchError((_) => 'unsupportedOS');
    if (status == 'available') return PostWriterChoice.onDevice;
    return claudeKey == null ? PostWriterChoice.none : PostWriterChoice.claude;
  }

  /// Why the iPhone can't write the post itself, in words.
  Future<String> whyNotOnDevice() async {
    final status = await composer.postWriterStatus().catchError((_) => 'unsupportedOS');
    return switch (status) {
      'notEnabled' => 'Apple Intelligence is off on this iPhone (Settings → Apple Intelligence & Siri).',
      'notReady' => 'Apple Intelligence is still getting ready on this iPhone.',
      'notEligible' => "This iPhone can't run Apple Intelligence.",
      _ => 'Writing on the iPhone needs iOS 26 and Apple Intelligence.',
    };
  }

  Future<PostDraft> write({required String transcript, required String videoTitle, String? claudeKey}) async {
    switch (await choose(claudeKey)) {
      case PostWriterChoice.onDevice:
        try {
          final d = await composer.writePost(transcript, videoTitle);
          return PostDraft(title: d.title, caption: d.caption, hashtags: d.hashtags);
        } on PlatformException catch (e) {
          // Apple Intelligence went away or failed: fall back to Claude when there's a key.
          if (claudeKey == null) throw AiException(e.message ?? "The post couldn't be written on this iPhone.");
          return claude.writePost(claudeKey, transcript: transcript, videoTitle: videoTitle);
        }
      case PostWriterChoice.claude:
        return claude.writePost(claudeKey!, transcript: transcript, videoTitle: videoTitle);
      case PostWriterChoice.none:
        throw AiException(await whyNotOnDevice(), needsKey: true);
    }
  }
}
