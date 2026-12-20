// Uses the same FIXTURE_DIR as export_pipeline_test.dart.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/features/editor/review_sheet.dart';
import 'package:reaction_studio/features/editor/source_stems.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('review a real mix without counting source vocals as mic speech', (tester) async {
    const dir = String.fromEnvironment('FIXTURE_DIR');
    final composer = ReactionComposer.instance;
    const source = '$dir/source.mp4';
    const camera = '$dir/cam_rotated.mp4';
    final src = await composer.probe(source).timeout(const Duration(seconds: 15));
    final cam = await composer.probe(camera).timeout(const Duration(seconds: 15));
    var project = ReactionProject(
      id: 'review',
      createdAt: DateTime.now(),
      sourceId: 's',
      sourceFile: source,
      sourceTitle: 'Review',
      sourceDuration: src.durationSec,
      sourceWidth: src.width,
      sourceHeight: src.height,
      sourceFps: src.fps,
      cameraFile: camera,
      cameraDuration: math.min(src.durationSec, cam.durationSec),
      micVolume: 0,
      events: const [TimelineEvent(0, TimelineEventType.play, 0)],
      aspect: AspectPreset.portrait916,
      layouts: const {},
    );
    // The standard fixture has a 440 Hz source and an 880 Hz camera tone.
    final notes = await composer.scanWhistles(camera);
    expect(notes.first.hz.first, closeTo(880, 10));
    expect(await composer.scanWhistles(source), isEmpty);
    final enhanced = '$dir/whistle-enhanced.caf';
    if (File(enhanced).existsSync()) File(enhanced).deleteSync();
    await composer.enhanceWhistles(camera, enhanced, notes, 'clear');
    final solo =
        buildExportRequest(
            project: project,
            aspect: project.aspect,
            spec: project.layoutFor(project.aspect),
            sourcePath: source,
            cameraPath: camera,
            outputPath: '',
          )
          ..micAudioPath = enhanced
          ..micVolume = 1
          ..whistleDuck = DuckSpec(starts: [0], ends: [6], level: 0);
    final soloPath = '$dir/whistle-solo.m4a';
    await composer.renderAudio(solo, soloPath);
    final result = await composer.inspectAudio(soloPath);
    expect(result.loudness.reduce(math.max), greaterThan(0.12));
    final preview = await composer.createPreview(solo);
    await composer.disposePreview(preview);
    // Optionally exercise the full local stem path with a separated fixture.
    if (File('$dir/vocals.wav').existsSync()) {
      final stems = await validateStems(['$dir/vocals.wav', '$dir/backing.wav'], composer, src.durationSec, (s) => s);
      project = project.copyWith(edit: project.edit.copyWith(stems: stems));
    }
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: SafeArea(
              child: ReviewSheet(
                project: project,
                composer: composer,
                features: const FeatureFlags(),
                position: 0,
                request: (p) => buildExportRequest(
                  project: p,
                  aspect: p.aspect,
                  spec: p.layoutFor(p.aspect),
                  sourcePath: source,
                  cameraPath: camera,
                  outputPath: '',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final limit = DateTime.now().add(const Duration(minutes: 2));
    while (find.byType(LinearProgressIndicator).evaluate().isNotEmpty && DateTime.now().isBefore(limit)) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('No audible signal'), findsOneWidget);
    expect(find.textContaining('correlation  ·  1.000'), findsOneWidget);
    expect(find.text('Where to add commentary'), findsOneWidget);
    expect(find.text('Pause source while I talk'), findsNothing);
  });
}
