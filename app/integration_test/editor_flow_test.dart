// Drives the editor on a simulator or device: the live preview, play and scrub, split and
// delete, background, zoom, undo, then an export with those edits.
//
//   flutter test integration_test/editor_flow_test.dart -d <simulator-id> \
//     --dart-define=FIXTURE_DIR=/abs/path
//
// FIXTURE_DIR must hold source.mp4 (landscape, 20 s, with sound) and camera.mp4 (portrait,
// 20 s, with someone speaking near the start, for captions). The test builds a library in
// FIXTURE_DIR/docs; the export lands there too.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/models/audio_items.dart';
import 'package:reaction_studio/core/models/effects.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/overlays.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/library_store.dart';
import 'package:reaction_studio/features/editor/editor_screen.dart';
import 'package:reaction_studio/features/editor/editor_timeline.dart';
import 'package:reaction_studio/features/editor/tool_panels.dart';
import 'package:shared_preferences/shared_preferences.dart';

const fixtureDir = String.fromEnvironment('FIXTURE_DIR');

/// Pumps frames until [done] holds, or fails after [timeout].
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 20),
  String reason = '',
}) async {
  final end = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting: $reason');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Scrolls the tool bar to [label] and taps it.
Future<void> tapTool(WidgetTester tester, String label) async {
  final tool = find.text(label);
  final bar = find.descendant(of: find.byType(ToolBar), matching: find.byType(Scrollable));
  // Back to the start of the tool bar, then forward to the tool.
  await tester.drag(bar, const Offset(3000, 0));
  await pause(tester, 300);
  await tester.scrollUntilVisible(tool, 80, scrollable: bar);
  await pause(tester, 300);
  await tester.tap(tool);
  await pause(tester, 400);
}

Future<void> pause(WidgetTester tester, int ms) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('edit a take and export it', (tester) async {
    expect(fixtureDir, isNotEmpty, reason: 'pass --dart-define=FIXTURE_DIR=...');
    final semantics = tester.ensureSemantics();
    final docs = Directory('$fixtureDir/docs');
    if (docs.existsSync()) docs.deleteSync(recursive: true);
    final paths = AppPaths(docs.path);
    Directory(paths.sourcesDir).createSync(recursive: true);
    Directory(paths.projectDir('p1')).createSync(recursive: true);
    File('$fixtureDir/source.mp4').copySync(paths.abs('sources/s1.mp4'));
    File('$fixtureDir/camera.mp4').copySync(paths.abs('projects/p1/camera.mp4'));

    final project = ReactionProject(
      id: 'p1',
      createdAt: DateTime.now(),
      sourceId: 's1',
      sourceFile: 'sources/s1.mp4',
      sourceTitle: 'Editor test',
      sourceDuration: 20,
      sourceWidth: 1280,
      sourceHeight: 720,
      sourceFps: 30,
      cameraFile: 'projects/p1/camera.mp4',
      cameraDuration: 20,
      events: const [
        TimelineEvent(0, TimelineEventType.play, 0),
        TimelineEvent(6, TimelineEventType.pause, 6),
        TimelineEvent(9, TimelineEventType.play, 6),
      ],
      aspect: AspectPreset.portrait916,
      layouts: const {},
    );
    final source = SourceItem(
      id: 's1',
      title: 'Editor test',
      file: 'sources/s1.mp4',
      thumbFile: 'sources/s1.mp4',
      duration: 20,
      width: 1280,
      height: 720,
      fps: 30,
      origin: 'files',
      createdAt: DateTime.now(),
    );
    final store = LibraryStore(paths);
    await store.save(LibraryData(sources: [source], projects: [project]));
    Future<ReactionProject> saved() async => (await store.load()).project('p1')!;

    final prefs = await SharedPreferences.getInstance();
    final router = GoRouter(
      initialLocation: '/export/p1',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(body: Text('library')),
          routes: [
            GoRoute(
              path: 'export/:projectId',
              builder: (context, state) => EditorScreen(projectId: state.pathParameters['projectId']!),
            ),
            GoRoute(
              path: 'player',
              builder: (context, state) => const Scaffold(body: Text('player')),
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appPathsProvider.overrideWithValue(paths),
          prefsProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp.router(theme: buildTheme(), routerConfig: router),
      ),
    );

    // The preview starts and draws into a texture.
    await pumpUntil(tester, () => find.byType(Texture).evaluate().isNotEmpty, reason: 'preview');
    await pumpUntil(
      tester,
      () => find.textContaining('/ 0:20').evaluate().isNotEmpty,
      reason: 'duration 0:20',
    );
    // ignore: avoid_print
    print('STEP preview shown');
    await pause(tester, 2500);

    // Play for a moment, then pause: the clock moves.
    await tester.tap(find.byTooltip('Play'));
    await pause(tester, 1800);
    await tester.tap(find.byTooltip('Pause'));
    await pause(tester, 300);
    expect(find.textContaining('0:00 /'), findsNothing, reason: 'playback moved the clock');
    // ignore: avoid_print
    print('STEP played');

    // Scrub to about 8 s by dragging the timeline.
    final timeline = find.byType(EditorTimeline);
    final box = tester.getRect(timeline);
    await tester.timedDragFrom(
      Offset(box.center.dx + 100, box.top + 60),
      const Offset(-200, 0),
      const Duration(milliseconds: 600),
    );
    await pause(tester, 800);
    // ignore: avoid_print
    print('STEP scrubbed');

    // Split at the playhead, select the part after it and delete it.
    await tester.tap(find.text('Split'));
    await pause(tester, 1200);
    var p = await saved();
    expect(p.edit.clips.length, 2, reason: 'split saved');
    final splitAt = p.edit.clips.first.end;
    expect(splitAt, greaterThan(2));
    await tester.tapAt(Offset(box.center.dx + 30, box.top + 79));
    await pause(tester, 300);
    await tester.tap(find.text('Delete'));
    await pause(tester, 1500);
    p = await saved();
    expect(p.edit.clips, [TakeClip(0, splitAt)], reason: 'second part deleted');
    // ignore: avoid_print
    print('STEP split and deleted, kept 0-${splitAt.toStringAsFixed(2)}');

    // Trim: select the clip and drag its end (now under the playhead) back about 1 s (40 px/s).
    await tester.tapAt(Offset(box.center.dx - 60, box.top + 79));
    await pause(tester, 300);
    expect(find.text('Delete'), findsOneWidget, reason: 'clip selected');
    await tester.timedDragFrom(
      tester.getCenter(find.bySemanticsLabel('Trim the end')),
      const Offset(-40, 0),
      const Duration(milliseconds: 500),
    );
    await pause(tester, 1500);
    p = await saved();
    final keptEnd = p.edit.clips.single.end;
    expect(keptEnd, closeTo(splitAt - 1, 0.25), reason: 'trimmed about a second off the end');
    await tester.tap(find.text('Done'));
    await pause(tester, 300);
    // ignore: avoid_print
    print('STEP trimmed to 0-${keptEnd.toStringAsFixed(2)}');

    // Background: orange, with spacing.
    await tapTool(tester, 'Background');
    await tester.tap(find.bySemanticsLabel('Colour').at(5));
    await pause(tester, 300);
    final slider = find.byType(Slider).first;
    await tester.tapAt(tester.getCenter(slider));
    await pause(tester, 1500);
    p = await saved();
    expect(p.edit.background.kind, BackgroundKind.color);
    expect(p.layoutFor(AspectPreset.portrait916).spacing, greaterThan(0));
    // ignore: avoid_print
    print('STEP background set');
    await pause(tester, 1500);
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // Zoom: pinch the video out.
    await tapTool(tester, 'Zoom');
    final preview = tester.getRect(find.byType(Texture));
    final centre = Offset(preview.center.dx, preview.top + preview.height * 0.25);
    final a = await tester.startGesture(centre - const Offset(20, 0));
    final b = await tester.startGesture(centre + const Offset(20, 0), pointer: 7);
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(centre - Offset(20.0 + i * 6, 0));
      await b.moveTo(centre + Offset(20.0 + i * 6, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await pause(tester, 1500);
    p = await saved();
    expect(p.edit.sourceZoom.keys.single.value.scale, greaterThan(1.5), reason: 'pinch zoomed in');
    // ignore: avoid_print
    print('STEP zoomed ${p.edit.sourceZoom.keys.single.value}');
    await pause(tester, 1500);

    // Undo removes the zoom; redo brings it back.
    await tester.tap(find.byTooltip('Undo'));
    await pause(tester, 1200);
    expect((await saved()).edit.sourceZoom.isEmpty, isTrue, reason: 'undo');
    await tester.tap(find.byTooltip('Redo'));
    await pause(tester, 1200);
    expect((await saved()).edit.sourceZoom.isEmpty, isFalse, reason: 'redo');
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // Sounds: a sound effect and music from the app's library, then text read aloud.
    Future<void> addFromLibrary(String menu, String name) async {
      await tapTool(tester, 'Sounds');
      await tester.tap(find.text(menu));
      await pause(tester, 800);
      await tester.tap(find.descendant(of: find.widgetWithText(ListTile, name), matching: find.text('Add')));
      await pause(tester, 1500);
    }

    await addFromLibrary('Sound effects', 'Pop');
    await pumpUntil(tester, () => find.text('Sound effect').evaluate().isNotEmpty, reason: 'sound panel');
    await pause(tester, 900);
    var audio = (await saved()).edit.audio;
    expect(audio.single.kind, AudioKind.effect);
    expect(audio.single.name, 'Pop');
    expect(File(paths.abs(audio.single.file)).existsSync(), isTrue, reason: 'the app sound was copied into the project');
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    await addFromLibrary('Music', 'Lo-fi chill');
    await pumpUntil(tester, () => find.text('Music').evaluate().isNotEmpty, reason: 'music panel');
    await pause(tester, 900);
    audio = (await saved()).edit.audio;
    final music = audio.firstWhere((a) => a.kind == AudioKind.music);
    expect((music.loop, music.duck, music.volume < 0.5), (true, true, true));
    // ignore: avoid_print
    print('STEP sounds added: ${audio.map((a) => '${a.name} ${a.start.toStringAsFixed(1)}+${a.duration.toStringAsFixed(1)}').join(', ')}');
    await pause(tester, 2500); // screenshot: the sounds on the timeline
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // A paid tool without its key says so, and stays off.
    await tapTool(tester, 'Sounds');
    await tester.tap(find.text('Natural voice'));
    await pause(tester, 800);
    expect(find.text('Natural voice needs your ElevenLabs API key'), findsOneWidget);
    await pause(tester, 1500); // screenshot: the key prompt
    await tester.tap(find.text('Not now'));
    await pause(tester, 500);
    expect((await saved()).edit.audio, hasLength(2));

    // Text to speech with the iPhone's voices (the simulator may have none that can write).
    await tapTool(tester, 'Sounds');
    await tester.tap(find.text('Text to speech'));
    await pause(tester, 800);
    await tester.enterText(find.byType(TextField), 'Watch this part closely.');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await pumpUntil(
      tester,
      () => find.text('Speech').evaluate().isNotEmpty || find.byType(SnackBar).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 30),
      reason: 'speech added or refused',
    );
    final spoke = find.text('Speech').evaluate().isNotEmpty;
    // ignore: avoid_print
    print('STEP text to speech: ${spoke ? 'added' : 'not available here'}');
    if (spoke) await tester.tap(find.byTooltip('Done'));
    await pause(tester, 600);

    // AutoCut (applied cuts are covered by the unit tests).
    await tapTool(tester, 'AutoCut');
    // No transcript yet: it offers to listen first.
    expect(find.text('Listen to my take'), findsOneWidget);
    await pause(tester, 1500); // screenshot: AutoCut
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // The AI clipper listens to the take and suggests clips (using one is covered by unit tests).
    await tapTool(tester, 'AI clipper');
    await tester.tap(find.widgetWithText(ChoiceChip, '15s'));
    await pause(tester, 300);
    await tester.tap(find.text('Find the best part'));
    await pumpUntil(tester, () => find.text('Use it').evaluate().isNotEmpty, timeout: const Duration(seconds: 60), reason: 'clips suggested');
    // ignore: avoid_print
    print('STEP clipper suggested ${find.text('Use it').evaluate().length} clips');
    await pause(tester, 1500); // screenshot: the clipper
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // Media made by fal.ai needs its key, and says so.
    await tapTool(tester, 'Media');
    await tester.tap(find.text('AI picture'));
    await pause(tester, 800);
    expect(find.text('AI picture needs your fal.ai API key'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await pause(tester, 500);

    // Effects: a flash at the playhead, and a dip to black at every cut.
    await tapTool(tester, 'Effects');
    await tester.tap(find.widgetWithText(ActionChip, 'Flash'));
    await pause(tester, 1200);
    expect((await saved()).edit.effects.single.kind, EffectKind.flash);
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);
    await tapTool(tester, 'Effects');
    final dip = find.widgetWithText(ChoiceChip, 'Dip to black');
    await tester.ensureVisible(dip);
    await pause(tester, 300);
    await tester.tap(dip);
    await pause(tester, 1200);
    expect((await saved()).edit.transition, CutTransition.fadeBlack);
    await pause(tester, 1500); // screenshot: the effects panel and lane
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // Cover: this frame, drawn by the export engine.
    await tapTool(tester, 'Cover');
    await tester.ensureVisible(find.text('Use this frame'));
    await tester.tap(find.text('Use this frame'));
    await pumpUntil(
      tester,
      () => find.descendant(of: find.byType(ToolPanel), matching: find.byType(Image)).evaluate().isNotEmpty,
      reason: 'cover preview drawn',
    );
    await pause(tester, 1500); // saved after a short delay; screenshot: the cover
    expect((await saved()).edit.cover, isNotNull);
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // Auto enhance looks at the frame and sets the light.
    await tapTool(tester, 'Adjust');
    await tester.ensureVisible(find.text('Auto enhance'));
    await pause(tester, 300);
    await tester.tap(find.text('Auto enhance'));
    var enhanced = false;
    for (var i = 0; i < 60 && !enhanced; i++) {
      await pause(tester, 250);
      final e = (await saved()).edit;
      enhanced = e.sourceAdjust.sharpen > 0 || e.cameraAdjust.sharpen > 0;
    }
    expect(enhanced, isTrue, reason: 'auto enhance applied');
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);
    // ignore: avoid_print
    print('STEP effects, cover and auto enhance set');

    // Captions, transcribed on the device.
    await tapTool(tester, 'Captions');
    await tester.tap(find.text('Transcribe my voice'));
    var heard = false;
    for (var i = 0; i < 90 && !heard; i++) {
      await pause(tester, 500);
      heard = (await saved()).edit.captions.hasTranscript;
    }
    if (heard) {
      final captions = (await saved()).edit.captions;
      final said = captions.cues.map((c) => c.text).join(' ').toLowerCase();
      // ignore: avoid_print
      print('STEP captions: ${captions.cues.length} cues: $said');
      expect(said, contains('reacting'));
      expect(captions.cues.first.start, greaterThan(0.5), reason: 'speech starts 1 s in');
    } else {
      // ignore: avoid_print
      print('STEP captions SKIPPED: no on-device speech model on this simulator');
    }
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // A text overlay, then the box style.
    await tapTool(tester, 'Text');
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await pause(tester, 1200);
    expect((await saved()).edit.overlays.single.text, 'Hello');
    await tester.tap(find.text('Box'));
    await pause(tester, 1200);
    expect((await saved()).edit.overlays.single.textLook, TextLook.box);
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);
    // ignore: avoid_print
    print('STEP text overlay added');

    // Colour: black and white video.
    await tapTool(tester, 'Adjust');
    await tester.tap(find.text('Mono'));
    await pause(tester, 1200);
    expect((await saved()).edit.sourceAdjust.saturation, 0);
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);

    // Lower the video while talking (needs the transcript), and cut the camera out.
    if (heard) {
      await tapTool(tester, 'Audio');
      final duck = find.text('Lower the video while I talk');
      await tester.ensureVisible(duck);
      await tester.tap(duck);
      await pause(tester, 1200);
      expect((await saved()).edit.captions.duck, isTrue);
      await tester.tap(find.byTooltip('Done'));
      await pause(tester, 300);
    }
    await tapTool(tester, 'Layout');
    final cutout = find.text('Cut out my background');
    await tester.ensureVisible(cutout);
    await tester.tap(cutout);
    await pause(tester, 1500);
    expect((await saved()).edit.cameraCutout, isTrue);
    await tester.tap(find.byTooltip('Done'));
    await pause(tester, 300);
    // ignore: avoid_print
    print('STEP adjust, duck and cut-out set');

    // The video's own timing: select its strip just before the playhead, play it at 2x, then
    // pause that stretch. The camera (and so the export's length) is unaffected.
    final strip = tester.getRect(find.byType(EditorTimeline));
    await tester.tapAt(Offset(strip.center.dx - 40, strip.top + 33));
    await pause(tester, 400);
    expect(find.text('Split video'), findsOneWidget, reason: 'video stretch selected');
    await tester.tap(find.textContaining('Speed'));
    await pause(tester, 600);
    await tester.tap(find.text('2×'));
    await pause(tester, 1500);
    var timing = (await saved()).edit.sourceTiming;
    expect(timing, isNotNull);
    expect(timing!.any((s) => s.speed == 2), isTrue, reason: 'a stretch plays at 2x');
    await tester.tap(find.text('Pause'));
    await pause(tester, 1500);
    timing = (await saved()).edit.sourceTiming!;
    expect(timing.first.freeze, isTrue, reason: 'the selected stretch now holds still');
    await tester.tap(find.text('Done'));
    await pause(tester, 300);
    // ignore: avoid_print
    print('STEP video timing: ${timing.map((s) => s.toString()).join(', ')}');

    // Export with the edits.
    await tester.tap(find.widgetWithText(FilledButton, 'Export'));
    await pause(tester, 800);
    await tester.tap(find.textContaining('Export 9:16'));
    await pumpUntil(
      tester,
      () => find.text('player').evaluate().isNotEmpty,
      // The simulator draws Core Image in software, far slower than an iPhone.
      timeout: const Duration(seconds: 420),
      reason: 'export finished',
    );
    p = await saved();
    final out = paths.abs(p.exports.single.file);
    final info = await ReactionComposer.instance.probe(out);
    // ignore: avoid_print
    print('STEP exported ${info.width}x${info.height} ${info.durationSec.toStringAsFixed(2)}s to $out');
    expect((info.width, info.height), (1080, 1920));
    expect(info.durationSec, closeTo(keptEnd, 0.15), reason: 'the export has the cut and trim');
    expect(info.hasAudio, isTrue);
    semantics.dispose();
  });
}
