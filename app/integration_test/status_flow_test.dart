// Writes a status on a simulator or device: the sheet, the composer, the real card and photo
// import, the library item, then a frame of the export with the card on top.
//
//   flutter test integration_test/status_flow_test.dart -d <simulator-id> \
//     --dart-define=FIXTURE_DIR=/abs/path
//
// FIXTURE_DIR must hold camera.mp4 (portrait). The test builds a library in
// FIXTURE_DIR/status_docs and leaves the card in each font (status_font_<n>.png) and the
// exported frame (status_frame.jpg) there.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/library_store.dart';
import 'package:reaction_studio/core/status_card.dart';
import 'package:reaction_studio/features/common/source_picker_sheet.dart';
import 'package:reaction_studio/features/studio/status_composer.dart';
import 'package:shared_preferences/shared_preferences.dart';

const fixtureDir = String.fromEnvironment('FIXTURE_DIR');

Future<void> pause(WidgetTester tester, int ms) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> pumpUntil(WidgetTester tester, bool Function() done, {required String reason}) async {
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting: $reason');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('write a status and react to it', (tester) async {
    expect(fixtureDir, isNotEmpty, reason: 'pass --dart-define=FIXTURE_DIR=...');
    final docs = Directory('$fixtureDir/status_docs');
    if (docs.existsSync()) docs.deleteSync(recursive: true);
    final paths = AppPaths(docs.path);
    Directory(paths.sourcesDir).createSync(recursive: true);
    Directory(paths.projectsDir).createSync(recursive: true);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const text = 'Which one would you pick? 🍕 or 🍔';

    // The card in every font, drawn with the device's own fonts.
    for (var i = 0; i < kStatusFonts.length; i++) {
      final png = await renderStatusCard(StatusSpec(text: text, font: i, color: i), const Size(1350, 1080));
      File('$fixtureDir/status_font_$i.png').writeAsBytesSync(png);
    }

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Consumer(
            builder: (context, ref, _) => Scaffold(
              body: Center(
                child: FilledButton(onPressed: () => showSourcePicker(context, ref), child: const Text('New')),
              ),
            ),
          ),
          routes: [
            GoRoute(path: 'status', builder: (context, state) => const StatusComposerScreen()),
            GoRoute(
              path: 'studio/:sourceId',
              builder: (context, state) => Scaffold(body: Text('studio ${state.pathParameters['sourceId']}')),
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appPathsProvider.overrideWithValue(paths), prefsProvider.overrideWithValue(prefs)],
        child: MaterialApp.router(theme: buildTheme(), routerConfig: router),
      ),
    );
    await pause(tester, 500);

    await tester.tap(find.text('New'));
    await pause(tester, 1500); // screenshot: the sheet with Write something
    await tester.tap(find.text('Write something'));
    await pumpUntil(tester, () => find.byType(StatusComposerScreen).evaluate().isNotEmpty, reason: 'the composer');
    await pause(tester, 1500); // screenshot: empty, with the hint
    await tester.enterText(find.byKey(const Key('status-text')), text);
    await pause(tester, 2000); // screenshot: typed
    for (var i = 1; i < kStatusFonts.length; i++) {
      await tester.tap(find.byKey(const Key('status-font')));
      await pause(tester, 1200); // screenshot: each font
    }
    await tester.tap(find.byKey(const Key('status-font'))); // back to the first font
    await tester.tap(find.byKey(const Key('status-colour')));
    await tester.tap(find.byKey(const Key('status-colour')));
    await pause(tester, 2000); // screenshot: blue
    await tester.tap(find.byKey(const Key('status-send')));
    await pumpUntil(tester, () => find.textContaining('studio ').evaluate().isNotEmpty, reason: 'the studio');

    final library = await LibraryStore(paths).load();
    expect(library.sources, hasLength(1));
    final source = library.sources.single;
    expect(source.origin, 'text');
    expect(source.isImage, isTrue);
    expect(source.title, 'Which one would you pick? 🍕 or 🍔');
    expect((source.width, source.height), (1350, 1080));
    expect(File(paths.abs(source.file)).existsSync(), isTrue);
    expect(find.text('studio ${source.id}'), findsOneWidget);

    // A frame of the export: the card on top, the camera below.
    final project = ReactionProject(
      id: 'p-status',
      createdAt: DateTime.now(),
      sourceId: source.id,
      sourceFile: source.file,
      sourceTitle: source.title,
      sourceDuration: 0,
      sourceWidth: source.width,
      sourceHeight: source.height,
      sourceFps: 0,
      cameraFile: 'camera.mp4',
      cameraDuration: 5,
      events: const [],
      aspect: AspectPreset.portrait916,
      layouts: const {},
      sourceIsImage: true,
    );
    final request = buildExportRequest(
      project: project,
      aspect: AspectPreset.portrait916,
      spec: LayoutSpec.defaultFor(AspectPreset.portrait916),
      sourcePath: paths.abs(source.file),
      cameraPath: '$fixtureDir/camera.mp4',
      outputPath: '$fixtureDir/status_unused.mp4',
    );
    final frame = '$fixtureDir/status_frame.jpg';
    await ReactionComposer.instance.renderFrame(request, 1, frame);
    expect(File(frame).existsSync(), isTrue);
  });
}
