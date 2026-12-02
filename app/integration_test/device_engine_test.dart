// Runs the embedded Python download engine through the real platform channel.
//
//   flutter test integration_test/device_engine_test.dart -d <simulator-or-iphone>
//
// Needs network access. Downloads two short public videos.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/services/device_engine.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final engine = DeviceEngine();

  testWidgets('python and yt-dlp start inside the app', (tester) async {
    final v = await engine.version();
    // ignore: avoid_print
    print('device engine: $v');
    expect(v['platform'], 'ios');
    expect(v['yt_dlp'], isNotEmpty);
  });

  testWidgets('a bad link comes back as a readable error', (tester) async {
    await expectLater(
      engine.resolve('not a link'),
      throwsA(isA<DeviceEngineException>().having((e) => e.message, 'message', contains('http'))),
    );
  });

  // (name, link, expected duration in seconds)
  for (final (name, url, seconds) in [
    ('youtube', 'https://www.youtube.com/watch?v=jNQXAC9IVRw', 19.0),
    ('x', 'https://twitter.com/captainamerica/status/719944021058060289', 3.2),
  ]) {
    testWidgets('resolves and downloads from $name on the device', (tester) async {
      final video = await engine.resolve(url);
      expect(video.qualities, isNotEmpty);
      final jobId = 'it-$name';
      var lastProgress = 0.0;
      final poll = Timer.periodic(const Duration(milliseconds: 400), (_) async {
        try {
          lastProgress = (await engine.progress(jobId)).progress;
        } on DeviceEngineException {
          // finished and forgotten
        }
      });
      final result = await engine.download(url, '720', jobId);
      poll.cancel();
      expect(File(result.path).existsSync(), isTrue);
      final info = await ReactionComposer.instance.probe(result.path);
      // ignore: avoid_print
      print('$name: ${video.platform} "${video.title}" -> ${info.width}x${info.height} '
          '${info.durationSec.toStringAsFixed(1)}s audio=${info.hasAudio} (last progress $lastProgress)');
      expect(info.width, greaterThan(0));
      // YouTube's DASH streams must not come out at twice their length (see fix_fragmented_mp4).
      expect(info.durationSec, closeTo(seconds, 1.0));
      expect(info.hasAudio, isTrue);
    });
  }
}
