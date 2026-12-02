// Downloads a real video through the Mac server with the app's own client, imports it like
// the Downloader screen does and checks it with the native probe.
//
//   flutter test integration_test/download_flow_test.dart -d <simulator-id> \
//     --dart-define=SERVER_URL=http://127.0.0.1:8787 --dart-define=TOKEN=... \
//     [--dart-define=VIDEO_URL=https://...]
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/download_api.dart';
import 'package:reaction_studio/core/services/media_import.dart';

const serverUrl = String.fromEnvironment('SERVER_URL');
const token = String.fromEnvironment('TOKEN');
const videoUrl = String.fromEnvironment(
  'VIDEO_URL',
  defaultValue: 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('resolve, download, fetch and import a real video', (tester) async {
    expect(serverUrl, isNotEmpty);
    final api = DownloadApi(baseUrl: serverUrl, token: token);
    final health = await api.testConnection();
    expect(health.ffmpeg, isTrue);

    final video = await api.resolve(videoUrl);
    expect(video.title, isNotEmpty);
    expect(video.qualities.first.id, 'best');

    final jobId = await api.startDownload(video.url, video.qualities.last.id);
    JobStatus status;
    final deadline = DateTime.now().add(const Duration(minutes: 4));
    var lastProgress = 0.0;
    do {
      await Future<void>.delayed(const Duration(seconds: 1));
      status = await api.status(jobId);
      expect(status.progress, greaterThanOrEqualTo(lastProgress), reason: 'progress only goes up');
      lastProgress = status.progress;
    } while (status.state != JobState.done &&
        status.state != JobState.error &&
        DateTime.now().isBefore(deadline));
    expect(status.state, JobState.done, reason: status.error ?? 'timed out');

    final tmp = p.join((await getTemporaryDirectory()).path, '$jobId.mp4');
    var received = 0;
    await api.fetchFile(jobId, tmp, onProgress: (got, _) => received = got);
    expect(received, greaterThan(10000));
    await api.delete(jobId);

    final paths = await AppPaths.load();
    final item = await MediaImporter(paths, ReactionComposer.instance).addFile(
      tmp,
      title: video.title,
      origin: 'download',
      move: true,
      url: video.url,
      platform: video.platform,
    );
    expect(item.width, greaterThan(0));
    expect(item.height, greaterThan(0));
    expect(item.duration, greaterThan(1));
    expect(item.thumbFile, isNotNull);
    expect(File(paths.abs(item.file)).existsSync(), isTrue);
    expect(File(tmp).existsSync(), isFalse, reason: 'moved, not copied');
    // ignore: avoid_print
    print('imported "${item.title}" ${item.width}x${item.height} ${item.duration.toStringAsFixed(1)}s from ${item.platform}');
  });
}
