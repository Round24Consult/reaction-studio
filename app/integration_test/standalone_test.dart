// Run on the iOS simulator with the export pipeline fixtures.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/app/router.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/library_store.dart';
import 'package:reaction_studio/core/services/video_import.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'editor_flow_test.dart' show pause, pumpUntil;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'import a rotated take and a silent clip, trim, render, reopen in editor',
    (tester) async {
      const fixtures = String.fromEnvironment('FIXTURE_DIR');
      final temp = await Directory.systemTemp.createTemp('rs-import-');
      final paths = AppPaths(temp.path);
      final composer = ReactionComposer.instance;
      final store = LibraryStore(paths);
      final importer = VideoImport(paths, composer);
      for (final file in ['cam_rotated.mp4', 'source_silent.mp4']) {
        final input = '$fixtures/$file';
        final original = await composer.probe(input);
        final id = await importer.save(
          input,
          title: file,
          saveProject: (project) =>
              store.save(LibraryData(projects: [project])),
        );
        final saved = (await store.load()).project(id)!;
        expect(saved.standalone, isTrue);
        expect(
          saved.aspect,
          file.startsWith('cam')
              ? AspectPreset.portrait916
              : AspectPreset.landscape169,
        );
        final project = saved.copyWith(
          edit: const TakeEdit(clips: [TakeClip(0.2, 0.7), TakeClip(1.0, 1.5)]),
        );
        final clip = paths.abs(project.cameraFile);
        final output = paths.abs('render-$file');
        final request = buildExportRequest(
          project: project,
          aspect: project.aspect,
          spec: project.layoutFor(project.aspect),
          sourcePath: clip,
          cameraPath: clip,
          outputPath: output,
          size: project.aspect.ratio > 1 ? (640, 360) : (360, 640),
        );
        expect(request.panes.single.fill, isFalse);
        expect(request.segments, isEmpty);
        expect(request.sourceVolume, 0);
        await composer.exportVideo('import-$id', request);
        final result = await composer.probe(output);
        expect(result.hasAudio, original.hasAudio);
        expect(result.durationSec, closeTo(1, 0.15));
        expect(await File(input).exists(), isTrue);
      }
      await Directory(paths.sourcesDir).create();
      await File('$fixtures/cam_rotated.mp4')
          .copy(paths.abs('sources/example.mp4'));
      await store.save(
        LibraryData(
          sources: [
            SourceItem(
              id: 'example',
              file: 'sources/example.mp4',
              title: 'Sample video',
              duration: 6,
              width: 540,
              height: 960,
              fps: 30,
              origin: 'files',
              createdAt: DateTime.now(),
            ),
          ],
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      final router = buildRouter();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appPathsProvider.overrideWithValue(paths),
            prefsProvider.overrideWithValue(prefs),
          ],
          child: MaterialApp.router(theme: buildTheme(), routerConfig: router),
        ),
      );
      await pumpUntil(
        tester,
        () => find.text('Edit video').evaluate().isNotEmpty,
        reason: 'home',
      );
      await tester.tap(find.text('Edit video'));
      await pause(tester, 600);
      expect(find.text('Choose from Photos'), findsOneWidget);
      expect(find.text('Choose from Files'), findsOneWidget);
      await tester.tap(find.text('Sample video'));
      final tile = find.byKey(const Key('timeline-cover'));
      await pumpUntil(
        tester,
        () => tile.evaluate().isNotEmpty,
        reason: 'native preview',
      );
      await pause(tester, 600);
      expect(find.text('Review'), findsNothing);
      expect(find.text('Whistle'), findsNothing);
      expect((await store.load()).projects.single.standalone, isTrue);
      await tester.tap(tile);
      await pumpUntil(
        tester,
        () => find.byKey(const Key('cover-preview')).evaluate().isNotEmpty,
        reason: 'cover',
      );
      await tester.pumpWidget(const SizedBox());
      await pause(tester, 500);
      router.dispose();
      await temp.delete(recursive: true);
    },
  );
}
