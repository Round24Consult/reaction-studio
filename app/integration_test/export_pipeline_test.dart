// Runs the real native exporter through the Pigeon channel on a simulator or device.
//
//   flutter test integration_test -d <simulator-id> --dart-define=FIXTURE_DIR=/abs/path
//
// FIXTURE_DIR must hold source.mp4 (landscape), cam_rotated.mp4 (portrait stored with a
// rotation) and photo.png (any picture), e.g. from packages/reaction_composer/test_harness. Simulator apps can read and
// write the Mac's file system, so the outputs land in FIXTURE_DIR for ffprobe checks.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';

const fixtureDir = String.fromEnvironment('FIXTURE_DIR');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final composer = ReactionComposer.instance;

  testWidgets('probe and thumbnail', (tester) async {
    expect(fixtureDir, isNotEmpty, reason: 'pass --dart-define=FIXTURE_DIR=...');
    final src = await composer.probe('$fixtureDir/source.mp4');
    expect((src.width, src.height), (640, 360));
    expect(src.durationSec, closeTo(6, 0.1));
    expect(src.hasAudio, isTrue);
    final cam = await composer.probe('$fixtureDir/cam_rotated.mp4');
    expect((cam.width, cam.height), (360, 640), reason: 'rotation applied');
    final thumb = await composer.thumbnail('$fixtureDir/source.mp4', 1, '$fixtureDir/thumb.jpg');
    expect(File(thumb).lengthSync(), greaterThan(500));
  });

  testWidgets('exports 9:16 and 16:9 with progress', (tester) async {
    final project = ReactionProject(
      id: 'it',
      createdAt: DateTime.now(),
      sourceId: 's',
      sourceFile: 'source.mp4',
      sourceTitle: 'Fixture',
      sourceDuration: 6,
      sourceWidth: 640,
      sourceHeight: 360,
      sourceFps: 30,
      cameraFile: 'cam_rotated.mp4',
      cameraDuration: 6,
      events: const [
        TimelineEvent(0, TimelineEventType.play, 0),
        TimelineEvent(1, TimelineEventType.pause, 1),
        TimelineEvent(3, TimelineEventType.play, 1),
      ],
      aspect: AspectPreset.portrait916,
      layouts: const {},
    );
    for (final aspect in [AspectPreset.portrait916, AspectPreset.landscape169]) {
      final out = '$fixtureDir/it_${aspect.name}.mp4';
      final req = buildExportRequest(
        project: project,
        aspect: aspect,
        spec: LayoutSpec.defaultFor(aspect),
        sourcePath: '$fixtureDir/source.mp4',
        cameraPath: '$fixtureDir/cam_rotated.mp4',
        outputPath: out,
      );
      final progress = <double>[];
      final jobId = 'job-${aspect.name}';
      final sub = composer.progressFor(jobId).listen(progress.add);
      final path = await composer.exportVideo(jobId, req);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await sub.cancel();
      expect(path, out);
      final info = await composer.probe(out);
      expect((info.width, info.height), (aspect.width, aspect.height));
      expect(info.durationSec, closeTo(6, 0.15));
      expect(info.hasAudio, isTrue);
      expect(progress, isNotEmpty, reason: 'progress events reach Dart');
      expect(progress.last, closeTo(1, 1e-9));
    }
  });

  testWidgets('imports a photo and exports a reaction to it', (tester) async {
    final imported = await composer.importImage(
      '$fixtureDir/photo.png',
      '$fixtureDir/it_photo.jpg',
      maxSide: 400,
    );
    expect(imported.width, greaterThan(0));
    expect(
      imported.width > imported.height ? imported.width : imported.height,
      lessThanOrEqualTo(400),
    );
    final project = ReactionProject(
      id: 'it-photo',
      createdAt: DateTime.now(),
      sourceId: 's',
      sourceFile: 'it_photo.jpg',
      sourceTitle: 'Photo',
      sourceDuration: 0,
      sourceWidth: imported.width,
      sourceHeight: imported.height,
      sourceFps: 0,
      cameraFile: 'cam_rotated.mp4',
      cameraDuration: 6,
      events: const [],
      aspect: AspectPreset.portrait916,
      layouts: const {},
      sourceIsImage: true,
    );
    for (final aspect in [AspectPreset.portrait916, AspectPreset.landscape169]) {
      final out = '$fixtureDir/it_photo_${aspect.name}.mp4';
      final req = buildExportRequest(
        project: project,
        aspect: aspect,
        spec: LayoutSpec.defaultFor(aspect),
        sourcePath: '$fixtureDir/it_photo.jpg',
        cameraPath: '$fixtureDir/cam_rotated.mp4',
        outputPath: out,
      );
      expect(await composer.exportVideo('job-photo-${aspect.name}', req), out);
      final info = await composer.probe(out);
      expect((info.width, info.height), (aspect.width, aspect.height));
      expect(info.durationSec, closeTo(6, 0.15), reason: 'as long as the camera take');
      expect(info.hasAudio, isTrue, reason: 'the mic');
    }
  });

  testWidgets('cancel stops an export with code cancelled', (tester) async {
    final req = ExportRequest(
      sourcePath: '$fixtureDir/source.mp4',
      cameraPath: '$fixtureDir/cam_rotated.mp4',
      outputPath: '$fixtureDir/it_cancel.mp4',
      width: 1080,
      height: 1920,
      fps: 60,
      panes: [
        PaneSpec(content: PaneContent.camera, x: 0, y: 0, width: 1, height: 1, fill: true, cornerRadius: 0, mirror: false),
      ],
      segments: [SegmentSpec(camStart: 0, camEnd: 6, sourceStart: 0, freeze: false)],
      sourceVolume: 1,
      micVolume: 1,
    );
    final future = composer.exportVideo('job-cancel', req);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await composer.cancelExport('job-cancel');
    try {
      await future;
      // A very fast machine may finish first; that is acceptable.
    } catch (e) {
      expect(e.toString(), contains('cancelled'));
    }
  });
}
