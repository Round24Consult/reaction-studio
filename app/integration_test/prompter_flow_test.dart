// Runs on iOS with --dart-define=FIXTURE_DIR pointing at a directory with
// camera.mp4. Camera hardware and (by default) the system PiP window are
// replaced. Source playback, project storage and export use real services.
import 'dart:async';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/library_store.dart';
import 'package:reaction_studio/core/status_card.dart';
import 'package:reaction_studio/features/common/source_picker_sheet.dart';
import 'package:reaction_studio/features/studio/lyric_prompt.dart';
import 'package:reaction_studio/features/studio/status_composer.dart';
import 'package:reaction_studio/features/studio/studio_screen.dart';
import 'package:reaction_studio/features/studio/teleprompter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'status_flow_test.dart' show pause, pumpUntil;

const _dir = String.fromEnvironment('FIXTURE_DIR');
// Pass --dart-define=TEST_PIP=true on devices with system PiP available.
const _testPiP = bool.fromEnvironment('TEST_PIP');

class _Camera extends CameraPlatform {
  _Camera(this.folder);
  final String folder;
  bool paused = false;
  bool open = false;
  @override
  Future<List<CameraDescription>> availableCameras() async => const [
    CameraDescription(name: 'test', lensDirection: CameraLensDirection.front, sensorOrientation: 90),
  ];
  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() => const Stream.empty();
  // CameraController awaits .first for the lifetime of the session.
  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => Completer<CameraErrorEvent>().future.asStream();
  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      Stream.value(const CameraInitializedEvent(0, 960, 540, ExposureMode.auto, true, FocusMode.auto, true));
  @override
  Future<int> createCameraWithSettings(CameraDescription cameraDescription, MediaSettings mediaSettings) async {
    if (!mediaSettings.enableAudio) throw StateError("The take needs microphone audio.");
    open = true;
    return 0;
  }

  @override
  Future<void> initializeCamera(int cameraId, {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async {}
  @override
  Future<void> lockCaptureOrientation(int cameraId, DeviceOrientation orientation) async {}
  @override
  Future<void> prepareForVideoRecording() async {}
  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) async {}
  @override
  Future<void> pauseVideoRecording(int cameraId) async {
    paused = true;
  }

  @override
  Future<void> resumeVideoRecording(int cameraId) async {
    paused = false;
  }

  @override
  Future<XFile> stopVideoRecording(int cameraId) async =>
      XFile((await File('$_dir/camera.mp4').copy('$folder/capture.mp4')).path);
  @override
  Widget buildPreview(int cameraId) => const ColoredBox(color: Color(0xff21739a));
  @override
  Future<void> dispose(int cameraId) async {
    open = false;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('record a private script and a scrolling lyric cue in Camera only', (tester) async {
    expect(_dir, isNotEmpty);
    final original = CameraPlatform.instance;
    final docs = Directory(_dir).createTempSync('prompt-');
    final camera = _Camera(docs.path);
    CameraPlatform.instance = camera;
    addTearDown(() => CameraPlatform.instance = original);
    final paths = AppPaths(docs.path);
    Directory(paths.sourcesDir).createSync();
    SharedPreferences.setMockInitialValues({'teleprompter.countdown': 1});
    final prefs = await SharedPreferences.getInstance();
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
        ),
        GoRoute(
          path: '/studio/:id',
          builder: (context, state) => StudioScreen(sourceId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: '/export/:id',
          builder: (context, state) => const Scaffold(body: Text('Saved')),
        ),
      ],
    );
    final scope = ProviderContainer(
      overrides: [
        appPathsProvider.overrideWithValue(paths),
        prefsProvider.overrideWithValue(prefs),
        featureFetchProvider.overrideWithValue((_) async => const FeatureFlags()),
      ],
    );
    addTearDown(scope.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp.router(routerConfig: router, theme: buildTheme(), debugShowCheckedModeBanner: false),
      ),
    );
    Future<void> tap(Finder target) async {
      await pumpUntil(tester, () => target.evaluate().isNotEmpty, reason: target.toString());
      await pause(tester, 450);
      await tester.tap(target);
    }

    const script =
        'Today I’ll show you how to record a tutorial on your phone.\n\n'
        'Start with a short script and keep the first line close to the camera.';
    if (!_testPiP) {
      const channel = MethodChannel('reaction_studio/floating_prompter');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'start') {
          expectSync(camera.open, isFalse);
          expectSync(call.arguments['script'], startsWith(script));
          return true;
        }
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(const MethodCall('stopped')),
          (_) {},
        );
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    Future<void> checkFloating() async {
      await tap(find.text('Float'));
      final stop = find.text('Stop floating');
      final error = find.byType(SnackBar);
      await pumpUntil(tester, () => stop.evaluate().isNotEmpty || error.evaluate().isNotEmpty, reason: 'iOS PiP');
      if (error.evaluate().isNotEmpty) fail(tester.widget<SnackBar>(error).content.toString());
      expect(camera.open, isFalse);
      await pause(tester, _testPiP ? 3000 : 500);
      await tap(stop);
      await pumpUntil(tester, () => find.text('Open Camera').evaluate().isEmpty, reason: 'closed PiP');
    }

    await tap(find.text('New'));
    await tap(find.text('Floating script'));
    await pause(tester, 500);
    await tester.enterText(find.byType(TextField), script);
    FocusManager.instance.primaryFocus?.unfocus();
    await checkFloating();
    expect(prefs.getString('teleprompter.script'), script);
    await prefs.remove('teleprompter.script');
    await tap(find.text('New'));
    await tap(find.text('Camera only'));
    await tap(find.text('Add script'));
    await pause(tester, 500);
    await tester.enterText(find.byType(TextField), script);
    FocusManager.instance.primaryFocus?.unfocus();
    await tap(find.text('Done'));
    await pause(tester, 600);
    expect(find.text(script), findsOneWidget);
    final panel = find.byKey(const Key('prompt-panel'));
    final grip = find.byKey(const Key('prompt-resize'));
    final initial = tester.getSize(panel);
    await tester.timedDrag(grip, const Offset(-55, 112), const Duration(milliseconds: 300));
    await pause(tester, 200);
    final expanded = tester.getSize(panel);
    expect(expanded.width, lessThan(initial.width));
    expect(expanded.height, greaterThan(initial.height));
    await tester.timedDrag(grip, const Offset(0, -52), const Duration(milliseconds: 300));
    await pause(tester, 200);
    final rehearsal = tester.getRect(panel);
    expect(rehearsal.height, lessThan(expanded.height));

    final reader = find.descendant(of: panel, matching: find.byType(Scrollable));
    final point = tester.getCenter(reader);
    await tester.tapAt(point);
    await pause(tester, 90);
    await tester.tapAt(point);
    await pause(tester, 600);
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).controller!.text, script);
    const edited = '$script\n\nReview the recording before sharing.';
    await tester.enterText(field, edited);
    FocusManager.instance.primaryFocus?.unfocus();
    await tap(find.text('Done'));
    await pause(tester, 600);
    expect(find.text(edited), findsOneWidget);
    expect(tester.getRect(panel), rehearsal);
    await tap(find.byTooltip('Hide teleprompter'));
    await pause(tester, 300);
    expect(find.text(edited), findsNothing);
    await tap(find.byTooltip('Show teleprompter'));
    await checkFloating();
    await pumpUntil(tester, () => find.text(edited).evaluate().isNotEmpty, reason: 'camera restored');
    expect(camera.open, isTrue);
    expect(tester.getRect(panel), rehearsal);
    for (final name in ['direct', 'lyrics']) {
      if (name == 'lyrics') {
        final item = await scope.read(statusSaverProvider)(
          const StatusSpec(text: script, scrollSeconds: 10, color: 5),
          statusCardSize(AspectPreset.portrait916),
        );
        await scope.read(libraryProvider.notifier).addSource(item);
        router.go('/studio/${item.id}');
        await tap(find.byTooltip('Camera only'));
        await pause(tester, 400);
        expect(find.byType(LyricPrompt), findsOneWidget);
        expect(find.text(edited), findsNothing);
        await tap(find.byTooltip('Top and bottom'));
        await pause(tester, 400);
        expect(find.byType(Teleprompter), findsNothing);
        await tap(find.byTooltip('Camera only'));
      }
      await tap(find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Start recording'));
      await pumpUntil(tester, () => find.text('Pause all').evaluate().isNotEmpty, reason: 'recording');
      await pause(tester, 1200);
      if (name == 'direct') {
        expect(tester.getRect(panel), rehearsal);
        await tap(find.byTooltip('Edit teleprompter'));
        await pause(tester, 600);
        expect(camera.paused, isTrue);
        expect(tester.widget<TextField>(field).controller!.text, edited);
        await tap(find.text('Done'));
        await pause(tester, 500);
        expect(camera.paused, isTrue);
        await tap(find.byTooltip('Resume'));
        await pumpUntil(tester, () => find.text('Pause all').evaluate().isNotEmpty, reason: 'resumed recording');
        expect(camera.paused, isFalse);
        expect(tester.getRect(panel), rehearsal);
      }
      await tap(find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Stop and save'));
      await pumpUntil(tester, () => find.text('Saved').evaluate().isNotEmpty, reason: 'saved project');
      final project = (await LibraryStore(paths).load()).projects.first;
      expect(project.standalone, name == 'direct');
      final output = paths.abs('$name.mp4');
      final request = buildExportRequest(
        project: project,
        aspect: project.aspect,
        spec: project.layoutFor(project.aspect),
        sourcePath: paths.abs(project.sourceFile),
        cameraPath: paths.abs(project.cameraFile),
        outputPath: output,
        size: (540, 960),
      );
      expect(request.panes.single.content, PaneContent.camera);
      expect(request.sourceVolume, 0);
      expect(request.overlays, isEmpty);
      final composer = scope.read(composerProvider);
      final preview = await composer.createPreview(request);
      await composer.disposePreview(preview);
      await composer.exportVideo(name, request);
      final result = await composer.probe(output);
      expect(result.hasAudio, isTrue);
      expect(result.durationSec, closeTo(project.cameraDuration, .1));
    }
  });
}
