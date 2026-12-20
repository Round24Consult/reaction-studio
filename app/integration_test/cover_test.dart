// Uses source.mp4 and cam_rotated.mp4 from the export pipeline fixtures.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/effects.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/library_store.dart';
import 'package:reaction_studio/features/editor/editor_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'editor_flow_test.dart' show pause, pumpUntil;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('choose a composite frame, save a title, undo, and render a photo', (tester) async {
    const dir = String.fromEnvironment('FIXTURE_DIR');
    final temp = await Directory.systemTemp.createTemp('rs-cover-');
    final paths = AppPaths(temp.path);
    await Directory(paths.projectDir('cover')).create(recursive: true);
    await Directory(paths.sourcesDir).create();
    await File('$dir/source.mp4').copy(paths.abs('sources/source.mp4'));
    await File('$dir/cam_rotated.mp4').copy(paths.abs('projects/cover/camera.mp4'));
    final composer = ReactionComposer.instance;
    final src = await composer.probe(paths.abs('sources/source.mp4'));
    final cam = await composer.probe(paths.abs('projects/cover/camera.mp4'));
    final project = ReactionProject(
      id: 'cover',
      createdAt: DateTime.now(),
      sourceId: 's',
      sourceFile: 'sources/source.mp4',
      sourceTitle: 'Cover test',
      sourceDuration: src.durationSec,
      sourceWidth: src.width,
      sourceHeight: src.height,
      sourceFps: src.fps,
      cameraFile: 'projects/cover/camera.mp4',
      cameraDuration: cam.durationSec,
      events: const [TimelineEvent(0, TimelineEventType.play, 0)],
      aspect: AspectPreset.portrait916,
      layouts: const {},
    );
    final store = LibraryStore(paths);
    await store.save(LibraryData(sources: const [], projects: [project]));
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appPathsProvider.overrideWithValue(paths), prefsProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: buildTheme(),
          home: const EditorScreen(projectId: 'cover'),
        ),
      ),
    );
    final tile = find.byKey(const Key('timeline-cover'));
    await pumpUntil(tester, () => tile.evaluate().isNotEmpty, reason: 'cover tile');
    await pause(tester, 500);
    await tester.tap(tile);
    final preview = find.byKey(const Key('cover-preview'));
    await pumpUntil(tester, () => preview.evaluate().isNotEmpty, reason: 'composite frame');
    await pause(tester, 500);
    final strip = find.byKey(const Key('cover-strip'));
    await tester.tapAt(tester.getCenter(strip));
    await pause(tester, 300);
    await tester.tap(find.text('Text'));
    await pause(tester, 500);
    await tester.enterText(find.byType(TextField), 'A new beat');
    await tester.tap(find.text('Done'));
    await pause(tester, 600);
    await tester.tap(find.text('Box'));
    await pause(tester, 700);
    await pumpUntil(
      tester,
      () => tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed != null,
      reason: 'title drawn',
    );
    await tester.tap(find.text('Save'));
    await pause(tester, 1500);
    final saved = (await store.load()).project(project.id)!.edit.cover!;
    expect(saved.title, 'A new beat');
    expect(saved.boxed, isTrue);
    expect(saved.time, closeTo(cam.durationSec / 2, 0.1));
    expect(File(paths.abs(saved.previewFile!)).lengthSync(), greaterThan(500));
    await tester.tap(find.byTooltip('Undo'));
    await pause(tester, 1200);
    expect((await store.load()).project(project.id)!.edit.cover, isNull);
    await tester.tap(find.byTooltip('Redo'));
    await pause(tester, 1200);
    expect((await store.load()).project(project.id)!.edit.cover, saved);
    await tester.tap(tile);
    await pause(tester, 500);
    await tester.tap(find.byTooltip('Next frame'));
    await tester.tap(find.byType(CloseButton));
    await pause(tester, 900);
    expect((await store.load()).project(project.id)!.edit.cover, saved);
    const photo = 'projects/cover/upload.jpg';
    await composer.importImage(paths.abs(saved.previewFile!), paths.abs(photo));
    final (request, at) = buildCoverRequest(
      project: project.copyWith(
        edit: project.edit.withCover(CoverSettings(time: 0, photoFile: photo, title: 'Photo')),
      ),
      aspect: project.aspect,
      spec: project.layoutFor(project.aspect),
      sourcePath: paths.abs(project.sourceFile),
      cameraPath: paths.abs(project.cameraFile),
      resolve: paths.abs,
    );
    final file = File(paths.abs('out.jpg'));
    await composer.renderFrame(request, at, file.path);
    expect(file.lengthSync(), greaterThan(500));
    await tester.pumpWidget(const SizedBox.shrink());
    await pause(tester, 400);
    await temp.delete(recursive: true);
  });
}
