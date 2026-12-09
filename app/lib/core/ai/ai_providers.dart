import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../social/http_errors.dart';
import 'acrcloud_client.dart';
import 'claude_client.dart';
import 'elevenlabs_client.dart';
import 'fal_client.dart';
import 'heygen_client.dart';
import 'post_writer.dart';

final elevenLabsProvider = Provider<ElevenLabsClient>((ref) => ElevenLabsClient(platformDio()));

final claudeProvider = Provider<ClaudeClient>((ref) => ClaudeClient(platformDio()));

final postWriterProvider = Provider<PostWriter>(
  (ref) => PostWriter(ref.watch(composerProvider), ref.watch(claudeProvider)),
);

final falProvider = Provider<FalClient>((ref) => FalClient(platformDio()));

final heyGenProvider = Provider<HeyGenClient>((ref) => HeyGenClient(platformDio()));

final acrCloudProvider = Provider<AcrCloudClient>((ref) => AcrCloudClient(platformDio()));
