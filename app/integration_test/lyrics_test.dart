import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/lyric_roll.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/core/status_card.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('silent lyrics become a reaction with camera audio and a paused source', (tester) async {
    const dir = String.fromEnvironment('FIXTURE_DIR');
    expect(dir, isNotEmpty);
    const movie = '$dir/lyrics.mp4';
    const out = '$dir/lyric-reaction.mp4';
    for (final f in [File(movie), File(out)]) {
      if (f.existsSync()) f.deleteSync();
    }
    final composer = ReactionComposer.instance;
    const aspect = AspectPreset.portrait916;
    final roll = LyricRoll(
      StatusSpec(text: List.generate(13, (i) => 'Whistle line ${i + 1}').join('\n'), color: 3, scrollSeconds: 5),
      statusCardSize(aspect),
    );
    addTearDown(roll.dispose);
    expect(roll.tileCount, greaterThan(2));
    await roll.write(composer, Directory(dir), movie);
    final info = await composer.probe(movie);
    expect(info.hasAudio, isFalse);
    expect(info.durationSec, closeTo(5, .04));
    expect((info.width, info.height), (900, 720));
    final project = ReactionProject(
      id: 'it-lyrics',
      createdAt: DateTime.now(),
      sourceId: 'lyrics',
      sourceFile: movie,
      sourceTitle: 'Lyrics',
      sourceDuration: info.durationSec,
      sourceWidth: info.width,
      sourceHeight: info.height,
      sourceFps: info.fps,
      cameraFile: '$dir/cam_rotated.mp4',
      cameraDuration: 6,
      sourceVolume: 0,
      events: const [
        TimelineEvent(0, TimelineEventType.play, 0),
        TimelineEvent(2, TimelineEventType.pause, 2),
        TimelineEvent(3, TimelineEventType.play, 2),
      ],
      aspect: aspect,
      layouts: const {},
    );
    final request = buildExportRequest(
      project: project,
      aspect: aspect,
      spec: project.layoutFor(aspect),
      sourcePath: movie,
      cameraPath: project.cameraFile,
      outputPath: out,
      size: (540, 960),
    );
    final id = await composer.createPreview(request);
    await composer.disposePreview(id);
    await composer.exportVideo('lyric-export', request);
    final reaction = await composer.probe(out);
    expect(reaction.hasAudio, isTrue);
    expect(reaction.durationSec, closeTo(6, .1));
  });
}
